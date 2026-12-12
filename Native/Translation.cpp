#include "Projection.hpp"
#include <numeric>

namespace {
constexpr int hiddenSize=512, layers=6;
struct Beam {
    std::vector<int64_t> sequence;
    float score=0;
    bool ended=false;
    int origin=0;
    // Normalized log probability allows hypotheses of unequal lengths to compete.
    float rank() const {
        return score/std::pow(float(5+sequence.size()+int(ended))/6.0f,0.84f);
    }
};
struct TensorNames {
    std::vector<std::string> text;
    std::vector<const char *> ptr;
    explicit TensorNames(bool input):text(input ? std::vector<std::string>{"encoder_attention_mask","input_ids","encoder_hidden_states"} :
        std::vector<std::string>{"logits"}) {
        for (int layer=0;layer<layers;++layer) {
            for(auto end:{".decoder.key",".decoder.value",".encoder.key",".encoder.value"})
                text.emplace_back(std::string(input?"past_key_values.":"present.")+std::to_string(layer)+end);
        }
        if (input) text.emplace_back("use_cache_branch");
        for (auto &name:text) ptr.push_back(name.c_str());
    }
};
bool loop(const std::vector<int64_t> &s, int tok) {
    if (s.size()<5) return false;
    size_t n=s.size();
    for (size_t i=0;i+2<n;++i) {
        if (s[i]==s[n-2] && s[i+1]==s[n-1] && s[i+2]==tok) return true;
    }
    return false;
}
}

struct TLTranslator {
    const int vocab;
    bool optimized=false;
    Ort::Session encoder,decoder;
    const TensorNames inputs{true}, outputs{false};
    explicit TLTranslator(const std::string &prefix, int size): vocab(size),
        encoder(tl::session(prefix+"-enc.onnx",2)),decoder(tl::projection::decoder(prefix+"-dec.onnx",optimized)) {
        if (decoder.GetInputCount()!=inputs.ptr.size() || decoder.GetOutputCount()!=outputs.ptr.size())
            throw std::runtime_error("wrong decoder");
        auto dims=decoder.GetOutputTypeInfo(0).GetTensorTypeAndShapeInfo().GetShape();
        if (dims.size()!=3 || dims.back()!=vocab) throw std::runtime_error("wrong vocabulary");
    }
    Beam infer(const int64_t *src, int n, int limit, int width) {
        std::vector<int64_t> mask(n*width,1);
        const char *keys[]={"input_ids","attention_mask"}, *y[]={"last_hidden_state"};
        Ort::Value values[]={tl::tensor(const_cast<int64_t *>(src),{1,n}),tl::tensor(mask.data(),{1,n})};
        auto encoded=encoder.Run(Ort::RunOptions{nullptr},keys,values,2,y,1);
        if (encoded[0].GetTensorTypeAndShapeInfo().GetElementCount()!=size_t(n*hiddenSize))
            throw std::runtime_error("invalid encoder state");
        const auto *single=encoded[0].GetTensorData<float>();
        std::vector<float> context(n*hiddenSize*width);
        for(int j=0;j<width;++j) std::copy_n(single,n*hiddenSize,context.data()+j*n*hiddenSize);
        std::array<std::vector<float>,4*layers> cache;
        std::vector<Beam> live(1), finished;
        bool useCache=false;
        for (int step=0;step<limit && !live.empty();++step) {
            const int batch=int(live.size());
            std::vector<int64_t> ids(batch);
            for (int j=0;j<batch;++j) ids[j]=step ? live[j].sequence.back() : vocab-1;
            std::vector<Ort::Value> args;
            args.reserve(inputs.ptr.size());
            args.push_back(tl::tensor(mask.data(),{batch,n}));
            args.push_back(tl::tensor(ids.data(),{batch,1}));
            args.push_back(tl::tensor(context.data(),{batch,n,hiddenSize}));
            float dummy=0;
            for (int k=0;k<4*layers;++k) {
                const int len=step==0 ? 0 : (k%4<2 ? step : n);
                args.push_back(tl::tensor(step ? cache[k].data() : &dummy,{batch,8,len,64}));
            }
            args.push_back(tl::tensor(&useCache,{1}));
            auto states=decoder.Run(Ort::RunOptions{nullptr},inputs.ptr.data(),args.data(),args.size(),outputs.ptr.data(),outputs.ptr.size());
            if (states[0].GetTensorTypeAndShapeInfo().GetElementCount()!=size_t(vocab*batch))
                throw std::runtime_error("invalid vocabulary");
            std::vector<Beam> next;
            for(int j=0;j<batch;++j) {
                auto p=states[0].GetTensorMutableData<float>()+j*vocab;
                // Suppress PAD, UNK and any path repeating its own trigram.
                p[1]=-INFINITY;
                const float top=*std::max_element(p,p+vocab-1);
                double mass=0;
                for (int k=0;k<vocab-1;++k) if (p[k]>top-24.0f) mass+=std::exp(p[k]-top);
                if (mass<=0 || !std::isfinite(top)) throw std::runtime_error("nonfinite decode");
                const float logz=top+float(std::log(mass));
                for(int f=0;f<width;++f) {
                    int token=int(std::max_element(p,p+vocab-1)-p);
                    float score=p[token]-logz;
                    p[token]=-INFINITY;
                    if (step==0 && token==0) continue;
                    if (step>0 && token!=0 && loop(live[j].sequence,token)) continue;
                    Beam path=live[j];
                    path.origin=j;
                    path.score+=score;
                    if (!token) {
                        path.ended=true;
                        finished.push_back(std::move(path));
                        if (f==0) break;
                    } else {
                        path.sequence.push_back(token);
                        next.push_back(std::move(path));
                    }
                }
            }
            auto better=[](const Beam &a,const Beam &b){ return a.rank()>b.rank(); };
            std::stable_sort(next.begin(),next.end(),better);
            if (next.size()>size_t(width)) next.resize(width);
            if (!finished.empty()) {
                std::stable_sort(finished.begin(),finished.end(),better);
                if (next.empty() || (finished.front().rank()>=next.front().rank() && finished.size()>=size_t(width))) break;
            }
            if (next.empty()) break;
            // Decoder KV follows the chosen parent. Encoder projections are
            // invariant across beams and subsequent calls return empty tensors.
            for (int k=0;k<4*layers;++k) {
                const bool cross=k%4>=2;
                if (step && cross) continue;
                const int block=(cross?n:step+1)*hiddenSize;
                if (states[k+1].GetTensorTypeAndShapeInfo().GetElementCount()!=size_t(batch*block))
                    throw std::runtime_error("invalid KV tensor");
                const auto *start=states[k+1].GetTensorData<float>();
                cache[k].resize(block*(cross ? width : int(next.size())));
                for(int j=0;j<(cross ? width : int(next.size()));++j)
                    std::copy_n(start+(cross ? 0 : next[j].origin)*block,block,cache[k].data()+j*block);
            }
            live=std::move(next);
            useCache=true;
        }
        if (!finished.empty()) return finished.front();
        if (!live.empty()) return live.front();
        throw std::runtime_error("no candidate");
    }
};

TLTranslator *tl_translator_open(const char *directory, int32_t from, int32_t to, int32_t size) {
    if (!directory || size<30000 || size>80000) return nullptr;
    const char *path=nullptr;
    if (from==3 && to==4) path="/zh-en";
    if (from==4 && to==3) path="/en-zh";
    if (from==11 && to==4) path="/ja-en";
    if (from==4 && to==11) path="/en-ja";
    if (from==100 && to==4) path="/tl-en";
    if (from==4 && to==100) path="/en-tl";
    if (!path) return nullptr;
    try { return new TLTranslator(std::string(directory)+path,size); }
    catch (...) {return nullptr;}
}
int32_t tl_translate(TLTranslator *net, const int64_t *input, int32_t n, int64_t *output, int32_t capacity,
                     int32_t width, float *meanLogProbability, int32_t *complete) {
    if (!net || !input || !output || !complete || !meanLogProbability || capacity<2 || capacity>192 ||
        width<1 || width>4 || n<1 || n>256 || std::any_of(input,input+n,[net](auto i){return i<0 || i>=net->vocab;}))
        return -1;
    try {
        auto b=net->infer(input,n,std::min(capacity,3*n+14),width);
        std::copy(b.sequence.begin(),b.sequence.end(),output);
        *complete=b.ended ? 1 : 0;
        *meanLogProbability=b.score/float(std::max<size_t>(1,b.sequence.size()+int(b.ended)));
        return int32_t(b.sequence.size());
    } catch (...) { return -1; }
}
void tl_translator_close(TLTranslator *s) { delete s; }

int32_t tl_is_optimized(TLTranslator *s) { return s && s->optimized; }
