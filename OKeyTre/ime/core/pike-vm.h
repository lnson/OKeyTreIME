// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Lightweight header-only PikeVM submatch extractor primitives shared by
// ahead-of-time generated automata (`*.generated.h`) and `imec`.

#ifndef OKEYTRE_ENGINE_PIKEVM_HPP_
#define OKEYTRE_ENGINE_PIKEVM_HPP_

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <type_traits>
#include <vector>

namespace okeytre {

inline constexpr int kMaxEquivalenceClasses = 128;

// Fixed-capacity bitset over equivalence class IDs (`0..<num_classes`).
struct ECBitSet {
  uint64_t lo = 0;
  uint64_t hi = 0;

  constexpr ECBitSet() = default;
  constexpr explicit ECBitSet(uint64_t low) : lo(low), hi(0) {}
  constexpr ECBitSet(uint64_t low, uint64_t high) : lo(low), hi(high) {}

  constexpr bool operator==(const ECBitSet& other) const = default;

  constexpr void Insert(int ec) noexcept {
    if (ec < 0 || ec >= kMaxEquivalenceClasses) return;
    if (ec < 64) {
      lo |= (uint64_t{1} << ec);
    } else {
      hi |= (uint64_t{1} << (ec - 64));
    }
  }

  constexpr bool Contains(int ec) const noexcept {
    if (ec < 0 || ec >= kMaxEquivalenceClasses) return false;
    if (ec < 64) {
      return ((lo >> ec) & uint64_t{1}) != 0;
    }
    return ((hi >> (ec - 64)) & uint64_t{1}) != 0;
  }

  constexpr uint64_t LowWord() const noexcept { return lo; }
  constexpr uint64_t HighWord() const noexcept { return hi; }
};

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

  constexpr PikeVMInst::Op GetOp() const noexcept {
    return static_cast<PikeVMInst::Op>(op_and_arg1 >> kOpShift);
  }
  constexpr int Arg1() const noexcept {
    return static_cast<int>(op_and_arg1 & kArg1Mask);
  }
  constexpr int Arg2() const noexcept { return static_cast<int>(arg2); }

  static constexpr CompactPikeVMInst Make(PikeVMInst::Op op, uint16_t arg1 = 0,
                                          uint16_t arg2 = 0) noexcept {
    return CompactPikeVMInst{
        static_cast<uint16_t>((static_cast<uint16_t>(op) << kOpShift) |
                              (arg1 & kArg1Mask)),
        arg2};
  }
  static constexpr CompactPikeVMInst MakeMatch() noexcept {
    return Make(PikeVMInst::Op::kMatch);
  }
  static constexpr CompactPikeVMInst MakeCharClass(
      uint16_t bitset_idx) noexcept {
    return Make(PikeVMInst::Op::kCharClass, bitset_idx);
  }
  static constexpr CompactPikeVMInst MakeJump(uint16_t target) noexcept {
    return Make(PikeVMInst::Op::kJump, target);
  }
  static constexpr CompactPikeVMInst MakeSplit(uint16_t first,
                                               uint16_t second) noexcept {
    return Make(PikeVMInst::Op::kSplit, first, second);
  }
  static constexpr CompactPikeVMInst MakeSaveTag(uint16_t tag_idx) noexcept {
    return Make(PikeVMInst::Op::kSaveTag, tag_idx);
  }
};

static_assert(sizeof(CompactPikeVMInst) == 4);
static_assert(std::is_trivially_copyable_v<CompactPikeVMInst>);

namespace detail {

inline void AddPikeVmThread(const CompactPikeVMInst* instructions,
                            size_t inst_count, int num_tags, int pc,
                            int* working_tags, int offset,
                            std::vector<int>& pcs, std::vector<int>& flat_tags,
                            std::vector<uint8_t>& visited) {
  if (pc < 0 || static_cast<size_t>(pc) >= inst_count) return;
  if (visited[static_cast<size_t>(pc)] != 0) return;
  visited[static_cast<size_t>(pc)] = 1;

  const CompactPikeVMInst inst = instructions[static_cast<size_t>(pc)];
  switch (inst.GetOp()) {
    case PikeVMInst::Op::kJump:
      AddPikeVmThread(instructions, inst_count, num_tags, inst.Arg1(),
                      working_tags, offset, pcs, flat_tags, visited);
      break;
    case PikeVMInst::Op::kSplit:
      AddPikeVmThread(instructions, inst_count, num_tags, inst.Arg1(),
                      working_tags, offset, pcs, flat_tags, visited);
      AddPikeVmThread(instructions, inst_count, num_tags, inst.Arg2(),
                      working_tags, offset, pcs, flat_tags, visited);
      break;
    case PikeVMInst::Op::kSaveTag: {
      const int tag_idx = inst.Arg1();
      const bool valid_tag =
          working_tags != nullptr && tag_idx >= 0 && tag_idx < num_tags;
      int prev_val = -1;
      if (valid_tag) {
        prev_val = working_tags[tag_idx];
        working_tags[tag_idx] = offset;
      }
      AddPikeVmThread(instructions, inst_count, num_tags, pc + 1, working_tags,
                      offset, pcs, flat_tags, visited);
      if (valid_tag) {
        working_tags[tag_idx] = prev_val;
      }
      break;
    }
    case PikeVMInst::Op::kCharClass:
    case PikeVMInst::Op::kMatch:
      pcs.push_back(pc);
      if (working_tags != nullptr && num_tags > 0) {
        flat_tags.insert(flat_tags.end(), working_tags,
                         working_tags + num_tags);
      }
      break;
  }
}

#if defined(_MSC_VER)
__declspec(noinline)
#elif defined(__GNUC__) || defined(__clang__)
__attribute__((noinline))
#endif
inline bool MatchPikeVmImpl(const CompactPikeVMInst* instructions,
                            size_t inst_count, const ECBitSet* bitsets,
                            int num_tags, const uint16_t* slice, int slice_len,
                            int (*classify)(const void*, uint16_t),
                            const void* classify_ctx,
                            std::vector<int>& out_tags) {
  if (instructions == nullptr || inst_count == 0) return false;
  const size_t tag_stride = num_tags > 0 ? static_cast<size_t>(num_tags) : 0;

  std::vector<uint8_t> visited(inst_count, 0);
  std::vector<int> current_pcs;
  std::vector<int> next_pcs;
  current_pcs.reserve(inst_count);
  next_pcs.reserve(inst_count);

  std::vector<int> current_tags;
  std::vector<int> next_tags;
  current_tags.reserve(inst_count * tag_stride);
  next_tags.reserve(inst_count * tag_stride);

  std::vector<int> initial_tags(tag_stride, -1);
  int* init_tag_ptr = tag_stride > 0 ? initial_tags.data() : nullptr;
  AddPikeVmThread(instructions, inst_count, num_tags, 0, init_tag_ptr, 0,
                  current_pcs, current_tags, visited);

  for (int step = 0; step < slice_len; ++step) {
    if (current_pcs.empty()) return false;
    const uint16_t ch = slice[step];
    const int ec = classify(classify_ctx, ch);

    next_pcs.clear();
    next_tags.clear();
    std::fill(visited.begin(), visited.end(), uint8_t{0});

    for (size_t i = 0; i < current_pcs.size(); ++i) {
      const int pc = current_pcs[i];
      const CompactPikeVMInst inst = instructions[static_cast<size_t>(pc)];
      if (inst.GetOp() == PikeVMInst::Op::kCharClass && bitsets != nullptr &&
          bitsets[inst.Arg1()].Contains(ec)) {
        int* thread_tags =
            tag_stride > 0 ? &current_tags[i * tag_stride] : nullptr;
        AddPikeVmThread(instructions, inst_count, num_tags, pc + 1, thread_tags,
                        step + 1, next_pcs, next_tags, visited);
      }
    }
    current_pcs.swap(next_pcs);
    current_tags.swap(next_tags);
  }

  for (size_t i = 0; i < current_pcs.size(); ++i) {
    const int pc = current_pcs[i];
    if (instructions[static_cast<size_t>(pc)].GetOp() ==
        PikeVMInst::Op::kMatch) {
      if (tag_stride > 0) {
        const int* winning_tags = &current_tags[i * tag_stride];
        out_tags.assign(winning_tags, winning_tags + tag_stride);
      } else {
        out_tags.clear();
      }
      return true;
    }
  }
  return false;
}

}  // namespace detail

// Shared non-template entry point used by generated automata (`*.generated.h`)
// with packed 4-byte `CompactPikeVMInst[]` bytecode and a deduplicated
// `ECBitSet[]` pool in `.rdata`.
inline bool MatchPikeVmSlice(const CompactPikeVMInst* instructions,
                             size_t inst_count, const ECBitSet* bitsets,
                             int num_tags, const uint16_t* slice, int slice_len,
                             int32_t (*classify)(uint16_t) noexcept,
                             std::vector<int>& out_tags) {
  using Fn = int32_t (*)(uint16_t) noexcept;
  return detail::MatchPikeVmImpl(
      instructions, inst_count, bitsets, num_tags, slice, slice_len,
      [](const void* ctx, uint16_t ch) -> int {
        return static_cast<int>((*static_cast<const Fn*>(ctx))(ch));
      },
      &classify, out_tags);
}

// Forward ordered Tagged-NFA (PikeVM) executed only on the winning rule's
// matched word slice when a rule has multiple variable-length segments.
struct RuleMatcher {
  std::vector<PikeVMInst> instructions;
  int num_tags = 0;

  template <typename ClassifyFn>
  bool MatchSliceWithClassifier(const uint16_t* slice, int slice_len,
                                ClassifyFn&& classify,
                                std::vector<int>& out_tags) const {
    using FnRef = std::remove_reference_t<ClassifyFn>;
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
    return detail::MatchPikeVmImpl(
        compact.data(), compact.size(),
        bitsets.empty() ? nullptr : bitsets.data(), num_tags, slice, slice_len,
        [](const void* ctx, uint16_t ch) -> int {
          return static_cast<int>((*static_cast<const FnRef*>(ctx))(ch));
        },
        &classify, out_tags);
  }
};

}  // namespace okeytre

#endif  // OKEYTRE_ENGINE_PIKEVM_HPP_
