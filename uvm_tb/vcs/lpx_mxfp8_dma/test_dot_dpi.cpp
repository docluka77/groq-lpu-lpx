// Standalone C++17 check. Compile only this translation unit with
// -I"$VCS_HOME/include". Add -DDOT_DPI_HIX to check the other DPI model.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <optional>
#ifdef DOT_DPI_HIX
#include "../../uvm_high_intensity_cross_ref/dpi_master_golden_ref.cpp"
#else
#include "../../uvm_lpx_mxfp8_dma/dpi_lpx_mxfp8_dma_ref.cpp"
#endif

namespace {
#ifdef DOT_DPI_HIX
constexpr auto reset_model = dpi_master_reset;
constexpr auto step_model = dpi_dot_step;
constexpr auto count_steps = dpi_get_module_steps;
#else
constexpr auto reset_model = dpi_lpx_mxfp8_dma_reset;
constexpr auto step_model = dpi_dot_engine_step;
constexpr auto count_steps = dpi_get_calls;
#endif
using Stream = std::array<svBitVecVal, 4>;

// Integer Q10 oracle. Keep the product as a rational with an unsigned
// numerator until after quantization, so negative lanes truncate to zero.
int q10(unsigned a, unsigned w, unsigned fraction_bits, int bias) {
  const unsigned unit = 1u << fraction_bits;
  const unsigned ea = (a & 127u) / unit;
  const unsigned ew = (w & 127u) / unit;
  const unsigned ma = a % unit + (ea ? unit : 0u);
  const unsigned mw = w % unit + (ew ? unit : 0u);
  const int exponent = static_cast<int>((ea ? ea : 1u) + (ew ? ew : 1u)) - 2 * bias;
  // Project limit on the combined exponent. The maximum numerator
  // is 225 * 2^22, and the largest denominator is 16 * 2^18.
  const int shift = 10 + (exponent > 12 ? 12 : exponent);
  unsigned numerator = ma * mw;
  unsigned denominator = unit * unit;
  if (shift < 0) denominator <<= -shift;
  else numerator <<= shift;
  const int magnitude = static_cast<int>(numerator / denominator);
  return ((a ^ w) & 128u) ? -magnitude : magnitude;
}

unsigned scale_q3(unsigned scale) {
  return (scale & 7u) + ((scale & 0x78u) ? 8u : 0u);
}

int floor_q6(int product) {
  return product < 0 ? -((-product + 63) / 64) : product / 64;
}

// Unbiased exponents indexed by the unsigned E4M3 field, independent
// of either model's scale decoder. Bit 7 aliases the positive encoding.
constexpr int exponents[] = {-6, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 8};

struct NvResult {
  unsigned sa, sw;
  int raw;
  uint32_t fp32;
  unsigned zeros;
  bool block, special;
};
std::optional<NvResult> pending;
unsigned outputs_checked = 0;

NvResult nv_result(unsigned sa, unsigned sw, bool skip, int tree,
                   bool special, unsigned zeros) {
  const int exponent = exponents[(sa & 127u) / 8] + exponents[(sw & 127u) / 8];
  const int shift = std::clamp(exponent, -7, 7);
  // The tree fits in 14 magnitude bits. Signed division truncates toward
  // zero in stage 2, unlike the floor used for the stage-1 Q6 product.
  const int raw = shift < 0 ? tree / (1 << -shift) : tree * (1 << shift);
  // All finite results are exactly representable in binary32. Only the
  // floating output is overridden by NaN, including NaN times zero.
  static_assert(sizeof(float) == sizeof(uint32_t) && std::numeric_limits<float>::is_iec559);
  const float value = std::ldexp(static_cast<float>(tree), exponent);
  uint32_t bits;
  std::memcpy(&bits, &value, sizeof(bits));
  const bool block = skip && ((sa & 127u) == 0 || (sw & 127u) == 0);
  return {sa, sw, raw, special ? 0x7fc00000u : bits, block ? 32u : zeros, block, special};
}

void check(unsigned mode, const Stream& a, const Stream& w, unsigned sa,
           unsigned sw, bool skip, int expected, bool special, int sum_q2 = 0,
           unsigned zeros = 0) {
  uint32_t valid, fp32, zero_lanes, block_skip, nan_inf;
  int raw, accum;
  step_model(1, mode, skip, 0, 0, sa, sw, a.data(), w.data(),
             &valid, &raw, &accum, &fp32, &zero_lanes, &block_skip, &nan_inf);
  // Check the preceding transaction. With accumulation disabled both
  // integer outputs must match, even for a special scale.
  if (pending) {
    const NvResult& p = *pending;
    if (valid != 1 || raw != p.raw || accum != p.raw || fp32 != p.fp32 ||
        zero_lanes != p.zeros || block_skip != p.block || nan_inf != p.special) {
      std::fprintf(stderr,
          "DOT_DPI_FAIL s2 sa=%02x sw=%02x valid=%u raw=%d accum=%d expected=%d "
          "fp32=%08x/%08x zeros=%u/%u block=%u/%d special=%u/%d\n",
          p.sa, p.sw, valid, raw, accum, p.raw, fp32, p.fp32, zero_lanes, p.zeros,
          block_skip, p.block, nan_inf, p.special);
      std::exit(EXIT_FAILURE);
    }
    ++outputs_checked;
    pending.reset();
  }
  if (mode == 5) {
    const int ea = 127 + exponents[(sa & 127u) / 8];
    const int ew = 127 + exponents[(sw & 127u) / 8];
    if (g_dot.s1_act_scale_q != ea || g_dot.s1_wt_scale_q != ew) {
      std::fprintf(stderr, "DOT_DPI_FAIL s1 sa=%02x sw=%02x act=%d/%d wt=%d/%d\n",
                   sa, sw, g_dot.s1_act_scale_q, ea, g_dot.s1_wt_scale_q, ew);
      std::exit(EXIT_FAILURE);
    }
    pending = nv_result(sa, sw, skip, expected, special, zeros);
  }
  // Inspect this transaction's sum before the stage-2 exponent shift.
  if (g_dot.s1_valid_q != 1 || g_dot.s1_tree_sum_q != expected ||
      g_dot.s1_nan_inf_q != special) {
    std::fprintf(stderr,
        "DOT_DPI_FAIL mode=%u a0=%08x w0=%08x sa=%02x sw=%02x skip=%d sum_q2=%d "
        "s1_valid=%d s1_sum=%d expected=%d special=%d expected_special=%d\n",
        mode, static_cast<unsigned>(a[0]), static_cast<unsigned>(w[0]),
        sa, sw, skip, sum_q2, g_dot.s1_valid_q, g_dot.s1_tree_sum_q,
        expected, g_dot.s1_nan_inf_q, special);
    std::exit(EXIT_FAILURE);
  }
}

unsigned sweep_fp8(unsigned mode) {
  const bool e4 = mode == 1;
  unsigned count = 0;
  for (unsigned a = 0; a < 256; ++a) {
    for (unsigned w = 0; w < 256; ++w) {
      // One active byte, all other lanes zero. Include both signed zeros
      // and special encodings, whose raw integer result is still observable.
      const bool special = e4 ? ((a & 127u) == 127 || (w & 127u) == 127)
                              : ((a & 124u) == 124 || (w & 124u) == 124);
      check(mode, Stream{a}, Stream{w}, 127, 127, (a ^ w) & 1u,
            q10(a, w, e4 ? 3 : 2, e4 ? 7 : 15), special);
      ++count;
    }
  }
  return count;
}

struct NvCase {
  unsigned a_word, w_word;
  bool repeat;
  int sum_q2;
};

// Known E2M1 values in half units: 1 -> +1, 2 -> +2, 7 -> +12,
// 9 -> -1, f -> -12. Mixed-sign pairs check reduction before rounding.
constexpr NvCase cases[] = {
    {0x01, 0x01, false,   1},
    {0x09, 0x01, false,  -1},
    {0x02, 0x02, false,   4},
    {0x91, 0x11, false,   0},
    {0x97, 0x17, false, 143},  // 12*12 - 1
    {0x1f, 0x17, false,-143},  // -12*12 + 1
    {0x77777777u, 0x77777777u, true,  32 * 12 * 12},
    {0xffffffffu, 0x77777777u, true, -32 * 12 * 12},
};

unsigned sweep_nvfp4(unsigned& negative_fractional) {
  unsigned count = 0;
  for (const NvCase& v : cases) {
    Stream a{v.a_word}, w{v.w_word};
    if (v.repeat) {
      a.fill(v.a_word);
      w.fill(v.w_word);
    }
    // Count zero E2M1 pairs independently of cancellation or scale.
    unsigned zeros = 0;
    for (unsigned k = 0; k < 32; ++k) {
      const unsigned mask = 7u << (4 * (k % 8));
      if (!(a[k / 8] & mask) || !(w[k / 8] & mask)) ++zeros;
    }
    for (unsigned sa = 0; sa < 256; ++sa) {
      for (unsigned sw = 0; sw < 256; ++sw) {
        const int product = v.sum_q2 * static_cast<int>(scale_q3(sa) * scale_q3(sw));
        if (product < 0 && product % 64 != 0) ++negative_fractional;
        const bool special = (sa & 127u) == 127 || (sw & 127u) == 127;
        check(5, a, w, sa, sw, (sa ^ sw) & 1u, floor_q6(product), special, v.sum_q2, zeros);
        ++count;
      }
    }
  }
  return count;
}
}  // namespace

int main() {
  reset_model();
  const unsigned before = count_steps();
  unsigned negative_fractional = 0;
  const unsigned nv = sweep_nvfp4(negative_fractional);
  // The first E4M3 input drains the last NVFP4 output across a mode change.
  const unsigned e4 = sweep_fp8(1);
  const unsigned e5 = sweep_fp8(2);
  const unsigned calls = count_steps() - before;
  constexpr unsigned sums = sizeof(cases) / sizeof(cases[0]);
  if (e4 != 65536 || e5 != 65536 || nv != sums * 65536 ||
      calls != e4 + e5 + nv || negative_fractional == 0 || pending || outputs_checked != nv) {
    std::fprintf(stderr, "DOT_DPI_FAIL incomplete sweep e4=%u e5=%u nv=%u calls=%u\n",
                 e4, e5, nv, calls);
    return EXIT_FAILURE;
  }
  std::printf("DOT_DPI_MODE5 exponent_pairs=%u outputs=%u\n", nv, outputs_checked);
  std::printf("DOT_DPI_PASS e4m3=%u e5m2=%u nvfp4_sums=%u scale_pairs_per_sum=%u "
              "nvfp4=%u negative_fractional=%u calls=%u\n",
              e4, e5, sums, nv / sums, nv, negative_fractional, calls);
  return EXIT_SUCCESS;
}
