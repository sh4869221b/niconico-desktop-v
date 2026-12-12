#pragma once
#include <cmath>

// Independent render reference, constant phase across shared-mode buffers.
inline short reference_sample(unsigned frame) {
    return short(1600 * std::sin(6.283185307179586 * 440 * frame / 44100));
}
