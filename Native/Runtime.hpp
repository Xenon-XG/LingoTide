#pragma once
#include "CTinglan.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace tl {
inline Ort::Env &environment() {
    struct Runtime {
        Ort::Env env{ORT_LOGGING_LEVEL_FATAL, "Tinglan"};
        Runtime() { env.DisableTelemetryEvents(); }
    };
    static Runtime runtime;
    return runtime.env;
}
inline Ort::SessionOptions options(int threads) {
    Ort::SessionOptions o;
    o.SetIntraOpNumThreads(threads);
    o.SetInterOpNumThreads(1);
    o.AddConfigEntry("session.intra_op.allow_spinning", "0");
    o.AddConfigEntry("session.inter_op.allow_spinning", "0");
    o.SetExecutionMode(ORT_SEQUENTIAL);
    o.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    o.DisableCpuMemArena();
    o.DisableMemPattern();
    return o;
}
inline Ort::Session session(const std::string &path, int threads) {
    auto opts=options(threads);
    return Ort::Session(environment(), path.c_str(), opts);
}
template<class T> Ort::Value tensor(T *data, std::initializer_list<int64_t> shape) {
    static const auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    size_t size = 1;
    for (int64_t n : shape) size *= n;
    return Ort::Value::CreateTensor<T>(mem, data, size, shape.begin(), shape.size());
}
}
