// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#include "pike-vm.h"

#include <cstddef>
#include <cstdint>
#include <random>
#include <string>
#include <vector>

#include "absl/types/span.h"
#include "gtest/gtest.h"

namespace okeytre {
namespace {

// One character class per non-empty subset of {a, b, c}; class `i` holds the
// letters set in the bits of `i + 1`.
constexpr ECBitSet kBitSets[] = {ECBitSet(1), ECBitSet(2), ECBitSet(3),
                                 ECBitSet(4), ECBitSet(5), ECBitSet(6),
                                 ECBitSet(7)};
constexpr int kClassCount = 7;

int32_t Classify(uint16_t c) noexcept { return c - 'a'; }

// Emits random regular expressions as PikeVM bytecode.
class ProgramGenerator {
 public:
  explicit ProgramGenerator(uint32_t seed) : rng_(seed) {}

  std::vector<CompactPikeVMInst> Generate(int& num_tags) {
    insts_.clear();
    num_tags_ = 0;
    Emit(/*depth=*/4);
    insts_.push_back(CompactPikeVMInst::MakeMatch());
    num_tags = num_tags_;
    return insts_;
  }

  int Pick(int n) {
    return static_cast<int>(rng_() % static_cast<uint32_t>(n));
  }

 private:
  uint16_t Here() const { return static_cast<uint16_t>(insts_.size()); }

  size_t Reserve() {
    insts_.push_back(CompactPikeVMInst::MakeMatch());
    return insts_.size() - 1;
  }

  // Splits to `body` or `skip`, preferring either one.
  void SetSplit(size_t at, uint16_t body, uint16_t skip, bool greedy) {
    insts_[at] = greedy ? CompactPikeVMInst::MakeSplit(body, skip)
                        : CompactPikeVMInst::MakeSplit(skip, body);
  }

  void Emit(int depth) {
    switch (depth == 0 ? 0 : Pick(6)) {
      case 0:
        insts_.push_back(CompactPikeVMInst::MakeCharClass(
            static_cast<uint16_t>(Pick(kClassCount))));
        break;
      case 1:  // concatenation
        Emit(depth - 1);
        Emit(depth - 1);
        break;
      case 2: {  // alternation
        const size_t split = Reserve();
        Emit(depth - 1);
        const size_t jump = Reserve();
        SetSplit(split, static_cast<uint16_t>(split + 1), Here(), true);
        Emit(depth - 1);
        insts_[jump] = CompactPikeVMInst::MakeJump(Here());
        break;
      }
      case 3: {  // optional
        const bool greedy = Pick(2) == 0;
        const size_t split = Reserve();
        Emit(depth - 1);
        SetSplit(split, static_cast<uint16_t>(split + 1), Here(), greedy);
        break;
      }
      case 4: {  // repetition, whose body may itself match nothing
        const bool greedy = Pick(2) == 0;
        const size_t split = Reserve();
        Emit(depth - 1);
        insts_.push_back(
            CompactPikeVMInst::MakeJump(static_cast<uint16_t>(split)));
        SetSplit(split, static_cast<uint16_t>(split + 1), Here(), greedy);
        break;
      }
      case 5: {  // capture
        const int tag = num_tags_;
        num_tags_ += 2;
        insts_.push_back(
            CompactPikeVMInst::MakeSaveTag(static_cast<uint16_t>(tag)));
        Emit(depth - 1);
        insts_.push_back(
            CompactPikeVMInst::MakeSaveTag(static_cast<uint16_t>(tag + 1)));
        break;
      }
    }
  }

  std::mt19937 rng_;
  std::vector<CompactPikeVMInst> insts_;
  int num_tags_ = 0;
};

// Returns whether the slice matched, after checking that `MatchPikeVmSlice`
// agrees with the PikeVM on the result and on every submatch.
bool ExpectSameAsPikeVm(const std::vector<CompactPikeVMInst>& insts,
                        int num_tags, const std::vector<uint16_t>& slice) {
  std::vector<int> expected_tags;
  std::vector<int> actual_tags(static_cast<size_t>(num_tags));
  const bool expected = internal::MatchPikeVmImpl(
      insts, kBitSets, num_tags, slice, Classify, expected_tags);
  const bool actual = MatchPikeVmSlice(insts, kBitSets, slice, &Classify,
                                       absl::MakeSpan(actual_tags));
  const std::string text(slice.begin(), slice.end());
  EXPECT_EQ(actual, expected) << text;
  if (expected && actual) {
    EXPECT_EQ(actual_tags, expected_tags) << text;
  }
  return expected;
}

TEST(PikeVmTest, BacktrackingPicksTheSameSubmatchesAsThePikeVm) {
  ProgramGenerator generator(/*seed=*/1);
  int matched = 0;
  for (int program = 0; program < 1000; ++program) {
    int num_tags = 0;
    const std::vector<CompactPikeVMInst> insts = generator.Generate(num_tags);
    ASSERT_LE(insts.size(), internal::kMaxBacktrackInsts);
    ASSERT_LE(static_cast<size_t>(num_tags), internal::kMaxBacktrackTags);

    // Every string over {a, b, c} of up to 5 letters.
    int count = 1;
    for (int len = 0; len <= 5; ++len, count *= 3) {
      for (int n = 0; n < count; ++n) {
        std::vector<uint16_t> slice;
        for (int i = 0, rest = n; i < len; ++i, rest /= 3) {
          slice.push_back(static_cast<uint16_t>('a' + rest % 3));
        }
        matched += ExpectSameAsPikeVm(insts, num_tags, slice) ? 1 : 0;
      }
    }
    ASSERT_FALSE(HasFailure()) << "program " << program;
  }
  EXPECT_GT(matched, 1000);
}

TEST(PikeVmTest, MatchesAcrossTheBacktrackingLengthLimit) {
  // ([abc]*)(a[abc]*)
  const std::vector<CompactPikeVMInst> insts = {
      CompactPikeVMInst::MakeSaveTag(0),   CompactPikeVMInst::MakeSplit(2, 4),
      CompactPikeVMInst::MakeCharClass(6), CompactPikeVMInst::MakeJump(1),
      CompactPikeVMInst::MakeSaveTag(1),   CompactPikeVMInst::MakeSaveTag(2),
      CompactPikeVMInst::MakeCharClass(0), CompactPikeVMInst::MakeSplit(8, 10),
      CompactPikeVMInst::MakeCharClass(6), CompactPikeVMInst::MakeJump(7),
      CompactPikeVMInst::MakeSaveTag(3),   CompactPikeVMInst::MakeMatch(),
  };
  const size_t limit = internal::kMaxBacktrackSlice;
  for (size_t len = limit - 1; len <= limit + 2; ++len) {
    std::vector<uint16_t> slice(len, 'b');
    EXPECT_FALSE(ExpectSameAsPikeVm(insts, 4, slice)) << len;
    slice[3] = 'a';
    slice[len - 2] = 'a';
    EXPECT_TRUE(ExpectSameAsPikeVm(insts, 4, slice)) << len;

    std::vector<int> tags(4);
    ASSERT_TRUE(MatchPikeVmSlice(insts, kBitSets, slice, &Classify,
                                 absl::MakeSpan(tags)));
    const int last_a = static_cast<int>(len) - 2;
    EXPECT_EQ(tags,
              (std::vector<int>{0, last_a, last_a, static_cast<int>(len)}));
  }
}

}  // namespace
}  // namespace okeytre
