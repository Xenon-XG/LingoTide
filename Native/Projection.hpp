#pragma once
#include "Runtime.hpp"
#include <fstream>
#include <string_view>

// OPUS only. Transform a private, hash-verified, in-memory copy. Neither the
// file nor the user's manifest is edited. This fuses the final vocabulary
// projection, which otherwise expands vocabulary*512 bytes to float every token.
// Match the exact signatures in both If subgraphs or use the original graph.
namespace tl::projection {
using View = std::string_view;
using Bytes = std::string;
inline uint64_t integer(View &v) {
    uint64_t n=0;
    for (int shift=0;shift<64 && !v.empty();shift+=7) {
        auto b=static_cast<unsigned char>(v.front());
        v.remove_prefix(1);
        n|=uint64_t(b & 127)<<shift;
        if (!(b&128)) return n;
    }
    throw std::runtime_error("invalid protobuf");
}
inline void writeNumber(Bytes &out,uint64_t n) {
    while (n>=128) { out.push_back(char((n&127)|128)); n>>=7; }
    out.push_back(char(n));
}
inline void field(Bytes &out,int id,View data) {
    writeNumber(out,8*id+2); writeNumber(out,data.size()); out.append(data);
}
struct Field {
    int number;
    View data, raw;
};
template<class Visit> void fields(View v, Visit visit) {
    while (!v.empty()) {
        auto start=v;
        auto key=integer(v);
        size_t n=0;
        switch (key&7) {
            case 0: (void)integer(v); break;
            case 1: n=8; break;
            case 2: n=integer(v); break;
            case 5: n=4; break;
            default: throw std::runtime_error("wire type");
        }
        if (n>v.size()) throw std::runtime_error("truncated field");
        auto payload=v.substr(0,n);
        v.remove_prefix(n);
        visit(Field{int(key>>3),payload,start.substr(0,start.size()-v.size())});
    }
}
inline View first(View proto,int number) {
    View result;
    fields(proto,[&](Field f){ if (f.number==number && result.empty()) result=f.data; });
    return result;
}
inline std::vector<View> values(View proto,int number) {
    std::vector<View> out;
    fields(proto,[&](Field f){ if (f.number==number) out.push_back(f.data); });
    return out;
}
inline Bytes branch(View graph) {
    constexpr auto weight="model.shared.weight_transposed_quantized";
    constexpr auto scale="model.shared.weight_merged_0_scale";
    constexpr auto zero="model.shared.weight_merged_0_zero_point";
    constexpr auto bias="final_logits_bias_merged_0";
    constexpr auto activation="/model/decoder/layers.5/final_layer_norm/Add_1_output_0";
    int mask=0,matched=0;
    Bytes result;
    fields(graph,[&](Field f){
        if (f.number!=1) { result.append(f.raw); return; }
        auto op=first(f.data,4), output=first(f.data,2);
        if (op=="DequantizeLinear" && output=="model.shared.weight_transposed" &&
            values(f.data,1)==std::vector<View>{weight,scale,zero}) { mask|=1; ++matched; return; }
        if (op=="MatMul" && output=="/lm_head/MatMul_output_0" &&
            values(f.data,1)==std::vector<View>{activation,"model.shared.weight_transposed"}) {
            Bytes node;
            for(auto s:{activation,weight,scale,zero,bias}) field(node,1,s);
            field(node,2,"logits"); field(node,3,"TinglanProjection");
            field(node,4,"DynamicQuantizeMatMul"); field(node,7,"com.microsoft");
            field(result,1,node);
            mask|=2; ++matched; return;
        }
        if (op=="Add" && output=="logits" && values(f.data,1)==std::vector<View>{"/lm_head/MatMul_output_0",bias}) {
            mask|=4; ++matched; return;
        }
        result.append(f.raw);
    });
    if (mask!=7 || matched!=3) throw std::runtime_error("projection changed");
    return result;
}
inline Bytes rewrite(View src, int level, int &count) {
    if (level==4) { ++count; return branch(src); }
    constexpr int path[]={7,1,5,6};
    Bytes dst;
    dst.reserve(src.size()+128);
    fields(src,[&](Field f){
        if (f.number==path[level] && (level!=1 || first(f.data,4)=="If") &&
            (level!=2 || first(f.data,1)=="else_branch" || first(f.data,1)=="then_branch")) {
            auto contents=rewrite(f.data,level+1,count);
            field(dst,f.number,contents);
        } else dst.append(f.raw);
    });
    if (level==0) {
        if (count!=2) throw std::runtime_error("expected two branches");
        Bytes opset;
        field(opset,1,"com.microsoft"); writeNumber(opset,16); writeNumber(opset,1);
        field(dst,8,opset);
    }
    return dst;
}
inline Bytes optimize(const std::string &path) {
    std::ifstream file(path,std::ios::binary|std::ios::ate);
    if (!file || file.tellg()<std::streamoff(40000000) || file.tellg()>std::streamoff(70000000))
        throw std::runtime_error("unexpected decoder");
    Bytes src(static_cast<size_t>(file.tellg()),'\0');
    file.seekg(0);
    if (!file.read(src.data(),std::streamsize(src.size()))) throw std::runtime_error("short read");
    int branches=0;
    return rewrite(src,0,branches);
}
inline Ort::Session decoder(const std::string &path,bool &optimized) {
    try {
        auto graph=optimize(path);
        auto opts=tl::options(2);
        Ort::Session result(tl::environment(),graph.data(),graph.size(),opts);
        optimized=true;
        return result;
    } catch (...) {
        optimized=false;
        return tl::session(path,2);
    }
}
}
