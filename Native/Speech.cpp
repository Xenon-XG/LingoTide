#include "Runtime.hpp"
#include <complex>
#include <fstream>
#include <numeric>
#include <sstream>
#include <locale>

using tl::tensor;
namespace {
constexpr double pi = 3.14159265358979323846;
constexpr int bins = 80, window = 400, hop = 160, fft = 512;
using Complex = std::complex<float>;

// Log Mel front end at 16 kHz. Windows, normalization and stacking differ
// between the two networks. Plans are immutable after construction.
struct FilterBank {
    std::array<float,window> weights{};
    std::array<Complex,fft/2> roots{};
    std::array<int,fft> reversed{};
    std::array<std::vector<std::pair<int,float>>,bins> bands;
    explicit FilterBank(bool speaker) {
        for (int i=0;i<window;++i) {
            const double c = std::cos(2*pi*i/(window-1));
            weights[i] = float(speaker ? std::pow(0.5-0.5*c,0.85) : 0.54-0.46*c);
        }
        for (int i=0;i<fft/2;++i) roots[i] = std::polar(1.0f,float(-2*pi*i/fft));
        for (int i=0;i<fft;++i) {
            int bit = 0;
            for (int k=0;k<9;++k) bit = bit*2 + ((i>>k)&1);
            reversed[i] = bit;
        }
        auto mel = [](double hz){ return 1127.0*std::log1p(hz/700.0); };
        double low=mel(20), high=mel(speaker ? 7600 : 8000);
        for (int i=0;i<fft/2;++i) {
            double location=(mel(i*16000.0/fft)-low)*(bins+1)/(high-low);
            for (int m=0;m<bins;++m) {
                double weight = 1-std::abs(location-(m+1));
                if (weight>0) bands[m].emplace_back(i,float(weight));
            }
        }
    }
    void transform(std::array<Complex,fft> &a) const {
        for (int n=2;n<=fft;n*=2) {
            for (int base=0;base<fft;base+=n) {
                for (int k=0;k<n/2;++k) {
                    auto &even=a[base+k], &odd=a[base+k+n/2];
                    const auto temp=odd*roots[k*(fft/n)];
                    odd=even-temp;
                    even+=temp;
                }
            }
        }
    }
    std::vector<float> run(const float *x, int count, bool speaker) const {
        const int frames = 1+(count-window)/hop;
        std::vector<float> output(frames*bins);
        std::array<float,bins> sum{};
        for (int t=0;t<frames;++t) {
            const auto p=x+hop*t;
            const float mean=std::accumulate(p,p+window,0.0f)/window;
            float previous = p[0]-mean;
            std::array<Complex,fft> a{};
            for (int i=0;i<window;++i) {
                const float current = p[i]-mean;
                a[reversed[i]] = (current-0.97f*previous)*weights[i]*(speaker ? 1.0f : 32768.0f);
                previous = current;
            }
            transform(a);
            std::array<float,fft/2> power;
            for (int i=0;i<fft/2;++i) power[i]=std::norm(a[i]);
            for (int i=0;i<bins;++i) {
                float e=0;
                for (auto &b:bands[i]) e+=power[b.first]*b.second;
                auto val=std::log(std::max(std::numeric_limits<float>::epsilon(),e));
                output[t*bins+i]=val;
                sum[i]+=val;
            }
        }
        if (speaker) {
            for (int t=0;t<frames;++t) for(int i=0;i<bins;++i) output[t*bins+i]-=sum[i]/frames;
        }
        return output;
    }
};
std::vector<float> stats(Ort::Session &session, const char *key) {
    Ort::AllocatorWithDefaultOptions allocator;
    const auto meta=session.GetModelMetadata();
    auto raw=meta.LookupCustomMetadataMapAllocated(key,allocator);
    if (!raw) throw std::invalid_argument("missing CMVN");
    std::istringstream stream(raw.get());
    stream.imbue(std::locale::classic());
    std::vector<float> values;
    for (float v; stream>>v;) {
        values.push_back(v);
        if (stream.peek()==',') stream.get();
    }
    if (values.size()!=560) throw std::invalid_argument("wrong CMVN dimension");
    return values;
}
float posterior(const float *p, int n, int top) {
    double sum=0;
    for (int i=0;i<n;++i) {
        const auto relative=p[i]-p[top];
        if (relative>-24) sum+=std::exp(relative);
    }
    return sum>0 ? float(1.0/sum) : 0;
}
// NeMo FastConformer CTC uses a different 80-bin, area-normalized Slaney
// spectrum, centered Hann windows and per-utterance feature normalization.
// It does not use the SenseVoice language, event or punctuation token IDs.
struct TagalogASR {
    Ort::Session model;
    std::array<float,window> hann{};
    std::array<std::vector<std::pair<int,float>>,bins> bands;
    std::vector<std::string> labels;
    explicit TagalogASR(const std::string &root):model(tl::session(root+"/fil.onnx",2)),labels(1025) {
        for (int i=0;i<window;++i) hann[i]=float(0.5-0.5*std::cos(2*pi*i/(window-1)));
        const double maximum = 15+27*std::log(8.0)/std::log(6.4);
        auto hz=[maximum](int k){
            const double m=maximum*k/(bins+1);
            return m<15 ? m*200.0/3.0 : 1000*std::exp((m-15)*std::log(6.4)/27);
        };
        for(int j=0;j<bins;++j) {
            const double left=hz(j),middle=hz(j+1),right=hz(j+2);
            for(int i=0;i<fft/2;++i) {
                const double f=i*16000.0/fft;
                const double w=std::min((f-left)/(middle-left),(right-f)/(right-middle));
                if (w>0) bands[j].emplace_back(i,float(w*2/(right-left)));
            }
        }
        std::ifstream input(root+"/fil-tokens.txt");
        std::string line;
        int index=0;
        while(std::getline(input,line)) {
            auto pos=line.rfind(' ');
            if (pos==std::string::npos || index>=1025 || std::stoi(line.substr(pos+1))!=index)
                throw std::invalid_argument("Tagalog label");
            auto piece=line.substr(0,pos);
            for (size_t k=0;(k=piece.find("▁",k))!=std::string::npos;++k) piece.replace(k,3," ");
            labels[index++]=std::move(piece);
        }
        if(index!=1025 || labels[0]!="<unk>" || labels[1024]!="<blk>") throw std::invalid_argument("Tagalog labels");
    }
    const char *decode(const float *pcm,int count,const FilterBank &plan,TLResult &r,std::string &text) {
        const int frames=count/hop;
        std::vector<float> mel(bins*frames);
        for(int t=0;t<frames;++t) {
            std::array<Complex,fft> spectrum{};
            for (int i=0;i<window;++i) {
                int p=t*hop+i-window/2;
                if(p>=0 && p<count) {
                    float sample=p ? pcm[p]-0.97f*pcm[p-1] : pcm[p];
                    spectrum[plan.reversed[i+(fft-window)/2]]=sample*hann[i];
                }
            }
            plan.transform(spectrum);
            for(int j=0;j<bins;++j) {
                float sum=0;
                for(auto &b:bands[j]) sum+=std::norm(spectrum[b.first])*b.second;
                mel[j*frames+t]=std::log(sum+1.0f/16777216.0f);
            }
        }
        for(int j=0;j<bins;++j) {
            auto x=mel.data()+j*frames;
            const double mean=std::accumulate(x,x+frames,0.0)/frames;
            double var=0;
            for(int i=0;i<frames;++i) var+=(x[i]-mean)*(x[i]-mean);
            const double stddev=std::sqrt(var/(frames-1))+1e-5;
            for(int i=0;i<frames;++i) x[i]=float((x[i]-mean)/stddev);
        }
        int64_t length=frames;
        const char *names[]={"audio_signal","length"}, *output[]={"logprobs"};
        Ort::Value args[]={tensor(mel.data(),{1,bins,frames}),tensor(&length,{1})};
        auto states=model.Run(Ort::RunOptions{nullptr},names,args,2,output,1);
        auto shape=states[0].GetTensorTypeAndShapeInfo().GetShape();
        if(shape.size()!=3 || shape[0]!=1 || shape[1]<=0 || shape[1]>frames || shape[2]!=1025)
            throw std::runtime_error("Tagalog shape");
        auto scores=states[0].GetTensorData<float>();
        int last=-1;
        double sum=0;
        r.language=100; // Internal route value only. The user selected this channel explicitly.
        r.languageScore=0;
        r.event=-1;
        for(int frame=0;frame<shape[1];++frame,scores+=1025) {
            int best=int(std::max_element(scores,scores+1025)-scores);
            if(best!=1024 && best!=last) {
                float confidence=posterior(scores,1025,best);
                if(best) text+=labels[best]; else { confidence=0; text+="…"; }
                r.weakestScore=std::min(r.weakestScore,confidence);
                sum+=std::log(std::max(1e-8f,confidence));
                ++r.tokenCount;
            }
            last=best;
        }
        if(r.tokenCount) r.tokenScore=float(std::exp(sum/r.tokenCount));
        return text.c_str();
    }
};
}

struct TLDetector {
    Ort::Session net;
    std::array<float,128> h{}, c{};
    explicit TLDetector(const std::string &root):net(tl::session(root+"/silero_vad.onnx",1)) {}
    float score(const float *pcm) {
        const char *inputs[]={"x","h","c"}, *outputs[]={"prob","new_h","new_c"};
        Ort::Value data[]={tensor(const_cast<float *>(pcm),{1,512}),tensor(h.data(),{2,1,64}),tensor(c.data(),{2,1,64})};
        auto v=net.Run(Ort::RunOptions{nullptr},inputs,data,3,outputs,3);
        std::copy_n(v[1].GetTensorData<float>(),128,h.begin());
        std::copy_n(v[2].GetTensorData<float>(),128,c.begin());
        return *v[0].GetTensorData<float>();
    }
};
TLDetector *tl_detector_open(const char *root) {
    try { return root ? new TLDetector(root) : nullptr; } catch (...) { return nullptr; }
}
float tl_detect(TLDetector *s, const float *pcm) {
    try { return s && pcm ? s->score(pcm) : -1; } catch (...) { return -1; }
}
void tl_detector_reset(TLDetector *s) { if (s) { s->h.fill(0); s->c.fill(0); } }
void tl_detector_close(TLDetector *s) { delete s; }
const char *tl_runtime_version(void) { return OrtGetApiBase()->GetVersionString(); }

struct TLRecognizer {
    Ort::Session asr, speaker, segmentation;
    const FilterBank voice{false}, identity{true};
    const std::vector<float> offset, scale;
    std::vector<std::string> labels;
    std::string text;
    std::unique_ptr<TagalogASR> tagalog;
    explicit TLRecognizer(const std::string &root,bool withTagalog):
        asr(tl::session(root+"/sensevoice.onnx",2)), speaker(tl::session(root+"/campplus.onnx",2)),
        segmentation(tl::session(root+"/segment.onnx",2)),
        offset(stats(asr,"neg_mean")), scale(stats(asr,"inv_stddev")), labels(25055) {
        if(withTagalog) tagalog=std::make_unique<TagalogASR>(root);
        std::ifstream input(root+"/tokens.txt");
        std::string line;
        int seen=0;
        while(std::getline(input,line)) {
            auto pos=line.rfind(' ');
            if (pos==std::string::npos) throw std::invalid_argument("label");
            int id=std::stoi(line.substr(pos+1));
            if (id<0 || id>=25055) throw std::invalid_argument("label index");
            std::string piece=line.substr(0,pos);
            for (size_t k=0;(k=piece.find("▁",k))!=std::string::npos;++k) piece.replace(k,3," ");
            labels[id]=std::move(piece);
            ++seen;
        }
        if (seen!=25055 || labels[24884]!="<|zh|>" || labels[24885]!="<|en|>" || labels[24892]!="<|ja|>") throw std::invalid_argument("labels");
    }
    const char *decode(const float *pcm, int count, int32_t language, TLResult &result) {
        text.clear();
        result={};
        result.weakestScore=1;
        if (language==100) return tagalog ? tagalog->decode(pcm,count,voice,result,text) : nullptr;
        auto features=voice.run(pcm,count,false);
        const int frames=int(features.size()/bins);
        int32_t steps=(frames-7)/6+1;
        std::vector<float> stacked(size_t(steps)*560);
        for (int t=0;t<steps;++t) {
            for (int i=0;i<560;++i) stacked[t*560+i]=(features[t*6*bins+i]+offset[i])*scale[i];
        }
        int32_t norm=14;
        const char *names[]={"x","x_length","language","text_norm"}, *out[]={"logits"};
        Ort::Value args[]={tensor(stacked.data(),{1,steps,560}),tensor(&steps,{1}),tensor(&language,{1}),tensor(&norm,{1})};
        auto values=asr.Run(Ort::RunOptions{nullptr},names,args,4,out,1);
        auto shape=values[0].GetTensorTypeAndShapeInfo().GetShape();
        if (shape.size()!=3 || shape[2]!=int64_t(labels.size())) throw std::runtime_error("logits shape");
        int previous=-1;
        double logScore=0;
        const float *p=values[0].GetTensorData<float>();
        for (int i=0;i<shape[1];++i,p+=shape[2]) {
            int winner=int(std::max_element(p,p+shape[2])-p);
            if (i==0) {
                result.language=(winner==24884 || winner==24886) ? 3 : (winner==24885 || winner==24887) ? 4 : (winner==24892 ? 11 : 0);
                result.languageScore=posterior(p,25055,winner);
            } else if (i==2) result.event=winner;
            else if (i>=4 && winner>2 && winner<24884 && previous!=winner) {
                text+=labels[winner];
                ++result.tokenCount;
                const float confidence=posterior(p,25055,winner);
                logScore+=std::log(std::max(1e-8f,confidence));
                if (labels[winner].find_first_not_of(" .,:;!?")!=std::string::npos)
                    result.weakestScore=std::min(result.weakestScore,confidence);
            }
            previous=winner;
        }
        if (result.tokenCount) result.tokenScore=float(std::exp(logScore/result.tokenCount));
        return text.c_str();
    }
    bool embedding(const float *pcm, int count, float *out) {
        auto f=identity.run(pcm,count,true);
        const char *input[]={"x"}, *output[]={"embedding"};
        auto x=tensor(f.data(),{1,int64_t(f.size()/80),80});
        auto results=speaker.Run(Ort::RunOptions{nullptr},input,&x,1,output,1);
        if (results[0].GetTensorTypeAndShapeInfo().GetElementCount()!=192) return false;
        const float *p=results[0].GetTensorData<float>();
        const double norm=std::sqrt(std::inner_product(p,p+192,p,0.0));
        if (!(norm>1e-8) || !std::isfinite(norm)) return false;
        for (int i=0;i<192;++i) out[i]=float(p[i]/norm);
        return true;
    }
};
TLRecognizer *tl_recognizer_open(const char *root, int32_t withTagalog) {
    try { return root ? new TLRecognizer(root,withTagalog==1) : nullptr; } catch (...) { return nullptr; }
}
const char *tl_recognize(TLRecognizer *s, const float *pcm, int32_t n, int32_t lang, TLResult *r) {
    if (!s || !pcm || !r || n<1600 || n>16*16000 || (lang!=0 && lang!=3 && lang!=4 && lang!=11 && lang!=100)) return nullptr;
    try { return s->decode(pcm,n,lang,*r); } catch (...) { return nullptr; }
}
int32_t tl_embedding(TLRecognizer *s, const float *pcm, int32_t n, float *out) {
    if (!s || !pcm || !out || n<6400 || n>16*16000) return 0;
    try { return s->embedding(pcm,n,out) ? 1 : 0; } catch (...) { return 0; }
}
int32_t tl_segments(TLRecognizer *s, const float *pcm, int32_t n, int32_t *classes, int32_t capacity) {
    if (!s || !pcm || !classes || n<4800 || n>160000 || capacity<=0) return -1;
    try {
        const char *inputs[]={"input_values"}, *outputs[]={"logits"};
        auto values=tensor(const_cast<float *>(pcm),{1,1,n});
        auto out=s->segmentation.Run(Ort::RunOptions{nullptr},inputs,&values,1,outputs,1);
        auto shape=out[0].GetTensorTypeAndShapeInfo().GetShape();
        if (shape.size()!=3 || shape[2]!=7 || shape[1]>capacity) return -1;
        auto data=out[0].GetTensorData<float>();
        for (int i=0;i<shape[1];++i,data+=7)
            classes[i]=int32_t(std::max_element(data,data+7)-data);
        return int32_t(shape[1]);
    } catch (...) {return -1;}
}
void tl_recognizer_close(TLRecognizer *s) { delete s; }
