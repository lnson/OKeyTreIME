// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Lightweight header-only PikeVM submatch extractor primitives shared by
// ahead-of-time generated automata (`*.generated.h`) and `imec`.

#ifndef OKEYTRE_ENGINE_PIKEVM_HPP_
#define OKEYTRE_ENGINE_PIKEVM_HPP_

#include <cstddef>
#include <cstdint>
#include <limits>
#include <type_traits>
#include <vector>

#include "absl/algorithm/container.h"
#include "absl/functional/function_ref.h"
#include "absl/types/span.h"

namespace okeytre {

inline constexpr int kMaxEquivalenceClasses = 128;

// Fixed-capacity bitset over equivalence class IDs (`0..<num_classes`).
struct ECBitSet {
  uint64_t words[2] = {};

  constexpr ECBitSet() = default;
  constexpr explicit ECBitSet(uint64_t low) : words{low, 0} {}
  constexpr ECBitSet(uint64_t low, uint64_t high) : words{low, high} {}

  constexpr bool operator==(const ECBitSet& other) const = default;

  constexpr void Insert(int ec) noexcept {
    if (ec < 0 || ec >= kMaxEquivalenceClasses) return;
    words[ec >> 6] |= uint64_t{1} << (ec & 63);
  }

  // Indexes the word instead of branching on it: which half a letter falls in
  // is hard to predict.
  constexpr bool Contains(int ec) const noexcept {
    if (ec < 0 || ec >= kMaxEquivalenceClasses) return false;
    return ((words[ec >> 6] >> (ec & 63)) & uint64_t{1}) != 0;
  }

  constexpr uint64_t LowWord() const noexcept { return words[0]; }
  constexpr uint64_t HighWord() const noexcept { return words[1]; }
};

static_assert(kMaxEquivalenceClasses == 128);
static_assert(std::is_trivially_copyable_v<ECBitSet>);

// Bytecode instruction for the deterministic ordered Thompson/PikeVM submatch
// extractor.
struct PikeVMInst {
  enum class Op : uint8_t {
    kMatch,
    kCharClass,
    kJump,
    kSplit,
    kSaveTag,
  };

  ECBitSet char_class;
  int16_t arg1 = 0;
  int16_t arg2 = 0;
  Op op = Op::kMatch;

  static constexpr PikeVMInst MakeMatch() noexcept {
    return PikeVMInst{{}, 0, 0, Op::kMatch};
  }
  static constexpr PikeVMInst MakeCharClass(ECBitSet bits) noexcept {
    return PikeVMInst{bits, 0, 0, Op::kCharClass};
  }
  static constexpr PikeVMInst MakeJump(int target) noexcept {
    return PikeVMInst{{}, static_cast<int16_t>(target), 0, Op::kJump};
  }
  static constexpr PikeVMInst MakeSplit(int first, int second) noexcept {
    return PikeVMInst{{},
                      static_cast<int16_t>(first),
                      static_cast<int16_t>(second),
                      Op::kSplit};
  }
  static constexpr PikeVMInst MakeSaveTag(int tag_idx) noexcept {
    return PikeVMInst{{}, static_cast<int16_t>(tag_idx), 0, Op::kSaveTag};
  }
};

static_assert(sizeof(PikeVMInst) <= 24);
static_assert(std::is_trivially_copyable_v<PikeVMInst>);

// 4-byte packed bytecode instruction for ahead-of-time generated automata
// (`*.generated.h`), indexing into a deduplicated `ECBitSet[]` pool.
struct CompactPikeVMInst {
  static constexpr uint16_t kOpShift = 13;
  static constexpr uint16_t kArg1Mask = (uint16_t{1} << kOpShift) - 1;

  uint16_t op_and_arg1 = 0;
  uint16_t arg2 = 0;

  constexpr CompactPikeVMInst() = default;
  constexpr CompactPikeVMInst(PikeVMInst::Op op, uint16_t arg1 = 0,
                              uint16_t arg2_val = 0) noexcept
      : op_and_arg1(static_cast<uint16_t>(
            (static_cast<uint16_t>(op) << kOpShift) | (arg1 & kArg1Mask))),
        arg2(arg2_val) {}

  constexpr PikeVMInst::Op GetOp() const noexcept {
    return static_cast<PikeVMInst::Op>(op_and_arg1 >> kOpShift);
  }
  constexpr uint16_t Arg1() const noexcept {
    return static_cast<uint16_t>(op_and_arg1 & kArg1Mask);
  }
  constexpr uint16_t Arg2() const noexcept { return arg2; }

  static constexpr CompactPikeVMInst MakeMatch() noexcept {
    return CompactPikeVMInst(PikeVMInst::Op::kMatch);
  }
  static constexpr CompactPikeVMInst MakeCharClass(
      uint16_t bitset_idx) noexcept {
    return CompactPikeVMInst(PikeVMInst::Op::kCharClass, bitset_idx);
  }
  static constexpr CompactPikeVMInst MakeJump(uint16_t target) noexcept {
    return CompactPikeVMInst(PikeVMInst::Op::kJump, target);
  }
  static constexpr CompactPikeVMInst MakeSplit(uint16_t first,
                                               uint16_t second) noexcept {
    return CompactPikeVMInst(PikeVMInst::Op::kSplit, first, second);
  }
  static constexpr CompactPikeVMInst MakeSaveTag(uint16_t tag_idx) noexcept {
    return CompactPikeVMInst(PikeVMInst::Op::kSaveTag, tag_idx);
  }
};

static_assert(sizeof(CompactPikeVMInst) == 4);
static_assert(std::is_trivially_copyable_v<CompactPikeVMInst>);

namespace internal {

inline void AddPikeVmThread(absl::Span<const CompactPikeVMInst> instructions,
                            size_t tag_stride, size_t pc, int* working_tags,
                            int offset, std::vector<size_t>& pcs,
                            std::vector<int>& flat_tags,
                            std::vector<uint8_t>& visited) {
  if (pc >= instructions.size()) return;
  if (visited[pc] != 0) return;
  visited[pc] = 1;

  const CompactPikeVMInst inst = instructions[pc];
  switch (inst.GetOp()) {
    case PikeVMInst::Op::kJump:
      AddPikeVmThread(instructions, tag_stride, inst.Arg1(), working_tags,
                      offset, pcs, flat_tags, visited);
      break;
    case PikeVMInst::Op::kSplit:
      AddPikeVmThread(instructions, tag_stride, inst.Arg1(), working_tags,
                      offset, pcs, flat_tags, visited);
      AddPikeVmThread(instructions, tag_stride, inst.Arg2(), working_tags,
                      offset, pcs, flat_tags, visited);
      break;
    case PikeVMInst::Op::kSaveTag: {
      const size_t tag_idx = inst.Arg1();
      const bool valid_tag = working_tags != nullptr && tag_idx < tag_stride;
      int prev_val = -1;
      if (valid_tag) {
        prev_val = working_tags[tag_idx];
        working_tags[tag_idx] = offset;
      }
      AddPikeVmThread(instructions, tag_stride, pc + 1, working_tags, offset,
                      pcs, flat_tags, visited);
      if (valid_tag) {
        working_tags[tag_idx] = prev_val;
      }
      break;
    }
    case PikeVMInst::Op::kCharClass:
    case PikeVMInst::Op::kMatch:
      pcs.push_back(pc);
      if (working_tags != nullptr && tag_stride > 0) {
        flat_tags.insert(flat_tags.end(), working_tags,
                         working_tags + tag_stride);
      }
      break;
  }
}

#if defined(_MSC_VER)
__declspec(noinline)
#elif defined(__GNUC__) || defined(__clang__)
__attribute__((noinline))
#endif
inline bool MatchPikeVmImpl(absl::Span<const CompactPikeVMInst> instructions,
                            absl::Span<const ECBitSet> bitsets, int num_tags,
                            absl::Span<const uint16_t> slice,
                            absl::FunctionRef<int(uint16_t)> classify,
                            std::vector<int>& out_tags) {
  if (instructions.empty()) return false;
  const size_t inst_count = instructions.size();
  const size_t tag_stride = num_tags > 0 ? static_cast<size_t>(num_tags) : 0;

  std::vector<uint8_t> visited(inst_count, 0);
  std::vector<size_t> current_pcs;
  std::vector<size_t> next_pcs;
  current_pcs.reserve(inst_count);
  next_pcs.reserve(inst_count);

  std::vector<int> current_tags;
  std::vector<int> next_tags;
  current_tags.reserve(inst_count * tag_stride);
  next_tags.reserve(inst_count * tag_stride);

  std::vector<int> initial_tags(tag_stride, -1);
  int* init_tag_ptr = tag_stride > 0 ? initial_tags.data() : nullptr;
  AddPikeVmThread(instructions, tag_stride, 0, init_tag_ptr, 0, current_pcs,
                  current_tags, visited);

  for (size_t step = 0; step < slice.size(); ++step) {
    if (current_pcs.empty()) return false;
    const int ec = classify(slice[step]);

    next_pcs.clear();
    next_tags.clear();
    absl::c_fill(visited, uint8_t{0});

    for (size_t i = 0; i < current_pcs.size(); ++i) {
      const size_t pc = current_pcs[i];
      const CompactPikeVMInst inst = instructions[pc];
      if (inst.GetOp() == PikeVMInst::Op::kCharClass &&
          inst.Arg1() < bitsets.size() && bitsets[inst.Arg1()].Contains(ec)) {
        int* thread_tags =
            tag_stride > 0 ? &current_tags[i * tag_stride] : nullptr;
        AddPikeVmThread(instructions, tag_stride, pc + 1, thread_tags,
                        static_cast<int>(step + 1), next_pcs, next_tags,
                        visited);
      }
    }
    current_pcs.swap(next_pcs);
    current_tags.swap(next_tags);
  }

  const auto winner = absl::c_find_if(current_pcs, [&](size_t pc) {
    return instructions[pc].GetOp() == PikeVMInst::Op::kMatch;
  });
  if (winner == current_pcs.end()) return false;

  const size_t thread = static_cast<size_t>(winner - current_pcs.begin());
  const int* winning_tags = current_tags.data() + thread * tag_stride;
  out_tags.assign(winning_tags, winning_tags + tag_stride);
  return true;
}

inline constexpr size_t kMaxBacktrackSlice = 31;
inline constexpr size_t kMaxBacktrackInsts = 128;
inline constexpr size_t kMaxBacktrackTags = 64;

// Ordered backtracking over the same bytecode. Branches are tried in priority
// order, so it picks the same submatches as the PikeVM. Each split is tried
// once per offset, and every loop goes through a split, which bounds the search
// to O(instructions * slice) without allocating.
struct Backtracker {
  const CompactPikeVMInst* insts;
  const ECBitSet* bitsets;
  uint8_t inst_count;
  uint8_t len;
  uint8_t tag_count;
  int8_t ecs[kMaxBacktrackSlice];        // class of each letter
  int8_t tags[kMaxBacktrackTags];        // offset, or -1 when not reached
  uint32_t visited[kMaxBacktrackInsts];  // for splits, one bit per offset

  // Every field can hold its largest value.
  static_assert(std::numeric_limits<decltype(inst_count)>::max() >=
                kMaxBacktrackInsts);
  static_assert(std::numeric_limits<decltype(len)>::max() >=
                kMaxBacktrackSlice);
  static_assert(std::numeric_limits<decltype(tag_count)>::max() >=
                kMaxBacktrackTags);
  static_assert(std::numeric_limits<std::decay_t<decltype(ecs[0])>>::max() >=
                kMaxEquivalenceClasses - 1);
  static_assert(std::numeric_limits<std::decay_t<decltype(tags[0])>>::max() >=
                kMaxBacktrackSlice);
  static_assert(std::numeric_limits<
                std::decay_t<decltype(tags[0])>>::is_signed);  // for -1
  static_assert(
      std::numeric_limits<std::decay_t<decltype(visited[0])>>::digits >
      kMaxBacktrackSlice);

  bool MatchesAt(CompactPikeVMInst char_class, size_t pos) const noexcept {
    return pos < len && bitsets[char_class.Arg1()].Contains(ecs[pos]);
  }

  bool Run(size_t pc, size_t pos) noexcept {
    while (pc < inst_count) {
      const CompactPikeVMInst inst = insts[pc];
      switch (inst.GetOp()) {
        case PikeVMInst::Op::kMatch:
          return pos == len;
        case PikeVMInst::Op::kCharClass:
          if (!MatchesAt(inst, pos)) return false;
          ++pos;
          ++pc;
          break;
        case PikeVMInst::Op::kJump:
          pc = inst.Arg1();
          break;
        case PikeVMInst::Op::kSplit: {
          const uint32_t bit = uint32_t{1} << pos;
          if ((visited[pc] & bit) != 0) return false;
          visited[pc] |= bit;
          // Skip a branch whose first letter cannot match.
          const CompactPikeVMInst first = insts[inst.Arg1()];
          if ((first.GetOp() != PikeVMInst::Op::kCharClass ||
               MatchesAt(first, pos)) &&
              Run(inst.Arg1(), pos)) {
            return true;
          }
          pc = inst.Arg2();
          break;
        }
        case PikeVMInst::Op::kSaveTag:
          if (const size_t tag = inst.Arg1(); tag < tag_count) {
            const int8_t previous = tags[tag];
            tags[tag] = static_cast<int8_t>(pos);
            if (Run(pc + 1, pos)) return true;
            tags[tag] = previous;
            return false;
          } else {
            ++pc;
            break;
          }
      }
    }
    return false;
  }
};

}  // namespace internal

// Shared non-template entry point used by generated automata (`*.generated.h`)
// with packed 4-byte `CompactPikeVMInst[]` bytecode and a deduplicated
// `ECBitSet[]` pool in `.rdata`. Word-sized slices are matched by backtracking
// on the stack; longer ones, and larger programs, run on the PikeVM.
// `out_tags` has one element per tag of the program and is only written on a
// match.
inline bool MatchPikeVmSlice(absl::Span<const CompactPikeVMInst> instructions,
                             absl::Span<const ECBitSet> bitsets,
                             absl::Span<const uint16_t> slice,
                             int32_t (*classify)(uint16_t) noexcept,
                             absl::Span<int> out_tags) {
  const size_t tag_count = out_tags.size();
  if (slice.size() <= internal::kMaxBacktrackSlice &&
      instructions.size() <= internal::kMaxBacktrackInsts &&
      tag_count <= internal::kMaxBacktrackTags) {
    // Members not listed here, `visited` in particular, start out zeroed.
    internal::Backtracker bt = {
        .insts = instructions.data(),
        .bitsets = bitsets.data(),
        .inst_count = static_cast<uint8_t>(instructions.size()),
        .len = static_cast<uint8_t>(slice.size()),
        .tag_count = static_cast<uint8_t>(tag_count),
    };
    for (size_t i = 0; i < slice.size(); ++i) {
      bt.ecs[i] = static_cast<int8_t>(classify(slice[i]));
    }
    absl::c_fill_n(bt.tags, tag_count, int8_t{-1});
    if (!bt.Run(0, 0)) return false;
    absl::c_copy_n(bt.tags, tag_count, out_tags.begin());
    return true;
  }
  std::vector<int> tags;
  if (!internal::MatchPikeVmImpl(instructions, bitsets,
                                 static_cast<int>(tag_count), slice, classify,
                                 tags)) {
    return false;
  }
  absl::c_copy(tags, out_tags.begin());
  return true;
}

// Forward ordered Tagged-NFA (PikeVM) executed only on the winning rule's
// matched word slice when a rule has multiple variable-length segments.
struct RuleMatcher {
  std::vector<PikeVMInst> instructions;
  int num_tags = 0;

  bool MatchSliceWithClassifier(absl::Span<const uint16_t> slice,
                                absl::FunctionRef<int(uint16_t)> classify,
                                std::vector<int>& out_tags) const {
    std::vector<CompactPikeVMInst> compact;
    std::vector<ECBitSet> bitsets;
    compact.reserve(instructions.size());
    for (const PikeVMInst& inst : instructions) {
      switch (inst.op) {
        case PikeVMInst::Op::kMatch:
          compact.push_back(CompactPikeVMInst::MakeMatch());
          break;
        case PikeVMInst::Op::kJump:
          compact.push_back(
              CompactPikeVMInst::MakeJump(static_cast<uint16_t>(inst.arg1)));
          break;
        case PikeVMInst::Op::kSplit:
          compact.push_back(
              CompactPikeVMInst::MakeSplit(static_cast<uint16_t>(inst.arg1),
                                           static_cast<uint16_t>(inst.arg2)));
          break;
        case PikeVMInst::Op::kSaveTag:
          compact.push_back(
              CompactPikeVMInst::MakeSaveTag(static_cast<uint16_t>(inst.arg1)));
          break;
        case PikeVMInst::Op::kCharClass: {
          const uint16_t idx = static_cast<uint16_t>(bitsets.size());
          bitsets.push_back(inst.char_class);
          compact.push_back(CompactPikeVMInst::MakeCharClass(idx));
          break;
        }
      }
    }
    return internal::MatchPikeVmImpl(compact, bitsets, num_tags, slice,
                                     classify, out_tags);
  }
};

}  // namespace okeytre

#endif  // OKEYTRE_ENGINE_PIKEVM_HPP_
