#pragma once
#include <vector>
#include <cmath>
#include <algorithm>

/// 窓付きsincによる読み直し。step倍の速さになる。上げるときは折り返しを除く
inline void ks_resample(const std::vector<float> &x, double step, float *out, int n) {
    const int half = 24, fine = 512;
    const double cut = step > 1 ? 1 / step : 1, reach = half / cut;
    std::vector<float> table(half * fine + 2, 0.f);
    for (int i = 0; i <= half * fine; ++i) {
        const double t = double(i) / fine, p = M_PI * t;
        table[i] = float((i ? std::sin(p) / p : 1) * (0.5 + 0.5 * std::cos(p / half)));
    }
    for (int i = 0; i < n; ++i) {
        const double c = i * step;
        const int a = std::max(0, int(std::ceil(c - reach))), b = std::min(int(x.size()) - 1, int(std::floor(c + reach)));
        double sum = 0;
        for (int k = a; k <= b; ++k) {
            const double t = std::fabs(k - c) * cut * fine;
            const int j = int(t);
            const float f = float(t - j);
            sum += x[k] * (table[j] * (1 - f) + table[j + 1] * f);
        }
        out[i] = float(sum * cut);
    }
}
