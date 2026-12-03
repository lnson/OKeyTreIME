// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Google Benchmark suite measuring the PikeVM submatch extractor (`pike-vm.h`):
//   1. `MatchPikeVmSlice` on typical Vietnamese syllable slices.
//   2. `MatchPikeVmSlice` scaling across short and long slices (`8..128` UTF-16
//      code units).
//   3. `MatchPikeVmSlice` early-exit rejection on non-matching input.
//   4. `RuleMatcher::MatchSliceWithClassifier` with a capturing lambda.

#include <cassert>
#include <cstddef>
#include <cstdint>
#include <string_view>
#include <vector>

#include "benchmark/benchmark.h"
#include "pike-vm.h"

namespace okeytre {
namespace {

// Equivalence classes for a synthetic syllable-like pattern:
//   (consonant+)(vowel+)(consonant*)(tone)
constexpr int32_t kEcConsonant = 0;
constexpr int32_t kEcVowel = 1;
constexpr int32_t kEcTone = 2;
constexpr int32_t kEcOther = 3;

int32_t ClassifyAscii(uint16_t ch) noexcept {
  switch (ch) {
    case 'a':
    case 'e':
    case 'i':
    case 'o':
    case 'u':
    case 'y':
      return kEcVowel;
    case 's':
    case 'f':
    case 'r':
    case 'x':
    case 'j':
      return kEcTone;
    default:
      return (ch >= 'a' && ch <= 'z') ? kEcConsonant : kEcOther;
  }
}

constexpr ECBitSet kBitSets[] = {
    ECBitSet(uint64_t{1} << kEcConsonant),
    ECBitSet(uint64_t{1} << kEcVowel),
    ECBitSet(uint64_t{1} << kEcTone),
};

// Pattern: (consonant+)(vowel+)(consonant*)(tone) with 8 capture tags (4 pairs)
// 0:  SaveTag(0)
// 1:  CharClass(0)        ; consonant
// 2:  Split(1, 3)         ; consonant+
// 3:  SaveTag(1)
// 4:  SaveTag(2)
// 5:  CharClass(1)        ; vowel
// 6:  Split(5, 7)         ; vowel+
// 7:  SaveTag(3)
// 8:  SaveTag(4)
// 9:  Split(10, 12)       ; consonant*
// 10: CharClass(0)
// 11: Jump(9)
// 12: SaveTag(5)
// 13: SaveTag(6)
// 14: CharClass(2)        ; tone
// 15: SaveTag(7)
// 16: Match
constexpr CompactPikeVMInst kCompactInsts[] = {
    CompactPikeVMInst::MakeSaveTag(0),   CompactPikeVMInst::MakeCharClass(0),
    CompactPikeVMInst::MakeSplit(1, 3),  CompactPikeVMInst::MakeSaveTag(1),
    CompactPikeVMInst::MakeSaveTag(2),   CompactPikeVMInst::MakeCharClass(1),
    CompactPikeVMInst::MakeSplit(5, 7),  CompactPikeVMInst::MakeSaveTag(3),
    CompactPikeVMInst::MakeSaveTag(4),   CompactPikeVMInst::MakeSplit(10, 12),
    CompactPikeVMInst::MakeCharClass(0), CompactPikeVMInst::MakeJump(9),
    CompactPikeVMInst::MakeSaveTag(5),   CompactPikeVMInst::MakeSaveTag(6),
    CompactPikeVMInst::MakeCharClass(2), CompactPikeVMInst::MakeSaveTag(7),
    CompactPikeVMInst::MakeMatch(),
};
constexpr int kNumTags = 8;

void BM_PikeVm_CompactDirect_ShortWord(benchmark::State& state) {
  constexpr std::u16string_view kWords[4] = {
      u"nghiengs",
      u"thuyenf",
      u"khuyur",
      u"vietj",
  };
  std::vector<int> out_tags;
  out_tags.reserve(kNumTags);
  size_t idx = 0;
  int64_t total_bytes = 0;
  while (state.KeepRunning()) {
    const std::u16string_view word = kWords[idx];
    idx = (idx + 1 == std::size(kWords)) ? 0 : (idx + 1);
    bool matched = MatchPikeVmSlice(
        kCompactInsts, kBitSets, kNumTags,
        absl::MakeConstSpan(reinterpret_cast<const uint16_t*>(word.data()),
                            word.size()),
        &ClassifyAscii, out_tags);
    assert(matched);
    benchmark::DoNotOptimize(matched);
    int* tags_ptr = out_tags.data();
    benchmark::DoNotOptimize(tags_ptr);
    total_bytes += static_cast<int64_t>(word.size() * sizeof(uint16_t));
  }
  state.SetItemsProcessed(state.iterations());
  state.SetBytesProcessed(total_bytes);
}
BENCHMARK(BM_PikeVm_CompactDirect_ShortWord);

void BM_PikeVm_CompactDirect_SliceScaling(benchmark::State& state) {
  const int len = static_cast<int>(state.range(0));
  std::vector<uint16_t> slice(static_cast<size_t>(len), 'n');
  slice[static_cast<size_t>(len / 2)] = 'a';
  slice[static_cast<size_t>(len - 1)] = 's';

  std::vector<int> out_tags;
  out_tags.reserve(kNumTags);
  int64_t total_bytes = 0;
  while (state.KeepRunning()) {
    bool matched = MatchPikeVmSlice(kCompactInsts, kBitSets, kNumTags, slice,
                                    &ClassifyAscii, out_tags);
    assert(matched);
    benchmark::DoNotOptimize(matched);
    int* tags_ptr = out_tags.data();
    benchmark::DoNotOptimize(tags_ptr);
    total_bytes += static_cast<int64_t>(slice.size() * sizeof(uint16_t));
  }
  state.SetItemsProcessed(state.iterations());
  state.SetBytesProcessed(total_bytes);
}
BENCHMARK(BM_PikeVm_CompactDirect_SliceScaling)
    ->Arg(8)
    ->Arg(32)
    ->Arg(64)
    ->Arg(128);

void BM_PikeVm_CompactDirect_Mismatch(benchmark::State& state) {
  constexpr std::u16string_view kNonMatch = u"12345678";
  std::vector<int> out_tags;
  out_tags.reserve(kNumTags);
  while (state.KeepRunning()) {
    bool matched = MatchPikeVmSlice(
        kCompactInsts, kBitSets, kNumTags,
        absl::MakeConstSpan(reinterpret_cast<const uint16_t*>(kNonMatch.data()),
                            kNonMatch.size()),
        &ClassifyAscii, out_tags);
    assert(!matched);
    benchmark::DoNotOptimize(matched);
  }
  state.SetItemsProcessed(state.iterations());
}
BENCHMARK(BM_PikeVm_CompactDirect_Mismatch);

void BM_PikeVm_RuleMatcher_CapturingLambda(benchmark::State& state) {
  RuleMatcher matcher;
  matcher.num_tags = kNumTags;
  matcher.instructions = {
      PikeVMInst::MakeSaveTag(0),
      PikeVMInst::MakeCharClass(kBitSets[0]),
      PikeVMInst::MakeSplit(1, 3),
      PikeVMInst::MakeSaveTag(1),
      PikeVMInst::MakeSaveTag(2),
      PikeVMInst::MakeCharClass(kBitSets[1]),
      PikeVMInst::MakeSplit(5, 7),
      PikeVMInst::MakeSaveTag(3),
      PikeVMInst::MakeSaveTag(4),
      PikeVMInst::MakeSplit(10, 12),
      PikeVMInst::MakeCharClass(kBitSets[0]),
      PikeVMInst::MakeJump(9),
      PikeVMInst::MakeSaveTag(5),
      PikeVMInst::MakeSaveTag(6),
      PikeVMInst::MakeCharClass(kBitSets[2]),
      PikeVMInst::MakeSaveTag(7),
      PikeVMInst::MakeMatch(),
  };

  constexpr std::u16string_view kWord = u"nghiengs";
  int32_t tone_ec = kEcTone;
  benchmark::DoNotOptimize(tone_ec);
  auto classify = [tone_ec](uint16_t ch) -> int32_t {
    if (ch == 's') return tone_ec;
    return ClassifyAscii(ch);
  };

  std::vector<int> out_tags;
  out_tags.reserve(kNumTags);
  while (state.KeepRunning()) {
    bool matched = matcher.MatchSliceWithClassifier(
        absl::MakeConstSpan(reinterpret_cast<const uint16_t*>(kWord.data()),
                            kWord.size()),
        classify, out_tags);
    assert(matched);
    benchmark::DoNotOptimize(matched);
    int* tags_ptr = out_tags.data();
    benchmark::DoNotOptimize(tags_ptr);
  }
  state.SetItemsProcessed(state.iterations());
}
BENCHMARK(BM_PikeVm_RuleMatcher_CapturingLambda);

}  // namespace
}  // namespace okeytre
