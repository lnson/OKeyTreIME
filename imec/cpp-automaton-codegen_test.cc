// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#include "cpp-automaton-codegen.h"

#include <string>
#include <string_view>

#include "absl/strings/cord.h"
#include "absl/strings/match.h"
#include "automaton-compiler.h"
#include "gtest/gtest.h"

namespace okeytre {
namespace {

TEST(CppAutomatonCodegenTest, GeneratesDeterministicHeaderCode) {
  constexpr std::string_view kSource = R"(
%name "MiniTelex"
%flag modern_tone = false
%map TONE(s, f) {
  [aáà] : á à
}
%%
d + d --> đ
(a) + [sf] --> {TONE($1, $0)}
)";

  CompiledAutomaton compiled;
  RuleCompileError err;
  ASSERT_TRUE(CompileAutomaton(kSource, compiled, err)) << err.Description();

  std::string cpp_first(GenerateCppAutomaton(compiled, "MiniTelexAutomaton"));

  EXPECT_TRUE(absl::StrContains(cpp_first, "#include \"pike-vm.h\""));
  EXPECT_TRUE(absl::StrContains(cpp_first, "struct MiniTelexAutomaton {"));
  EXPECT_TRUE(absl::StrContains(cpp_first, "bool modern_tone = false;"));
  EXPECT_TRUE(absl::StrContains(cpp_first, "RewriteToBuffer("));
  EXPECT_TRUE(absl::StrContains(cpp_first, "Classify(uint16_t c)"));
  EXPECT_TRUE(absl::StrContains(cpp_first, "ApplyRule("));

  // Verify deterministic output across multiple runs.
  absl::Cord cpp_second = GenerateCppAutomaton(compiled, "MiniTelexAutomaton");
  EXPECT_EQ(cpp_first, cpp_second);
}

TEST(CppAutomatonCodegenTest, EmitsFallbackAcceptChainForGuardedRule) {
  constexpr std::string_view kSource = R"(
%flag modernTone = false
%map GRAVE { o:ò, a:à }
%%
?modernTone ^(h)(o)(a) + f --> $1$2{GRAVE($3)}
^(h)([oa])([oa])       + f --> $1{GRAVE($2)}$3
)";

  CompiledAutomaton compiled;
  RuleCompileError err;
  ASSERT_TRUE(CompileAutomaton(kSource, compiled, err)) << err.Description();

  std::string code(GenerateCppAutomaton(compiled, "FallbackAutomaton"));
  EXPECT_TRUE(
      absl::StrContains(code, "if (this->modernTone) { out_rule_id = 0;"));
  EXPECT_TRUE(absl::StrContains(
      code, "out_rule_id = 1; out_match_start = 0; return true;"));
}

TEST(CppAutomatonCodegenTest, SkipsTheMatcherForPassThroughRules) {
  // Both rules have two variable-length parts, so finding their submatches
  // takes a matcher. The first one only passes the key through.
  constexpr std::string_view kSource = R"(
%%
^(a*(b|cc)a*) + s --> $1$0
^(d*)(e*f)    + s --> $2$1$0
)";

  CompiledAutomaton compiled;
  RuleCompileError err;
  ASSERT_TRUE(CompileAutomaton(kSource, compiled, err)) << err.Description();
  EXPECT_TRUE(compiled.rules[0].IsPassThrough());
  EXPECT_FALSE(compiled.rules[1].IsPassThrough());

  std::string code(GenerateCppAutomaton(compiled, "GuardAutomaton"));
  EXPECT_FALSE(absl::StrContains(code, "MatchPikeVm_0("));
  EXPECT_TRUE(absl::StrContains(code, "MatchPikeVm_1("));
  EXPECT_TRUE(absl::StrContains(code, "int tags[4];"));
}

TEST(CppAutomatonCodegenTest, KeepsTheMatcherWhenTheCaptureIsNotTheWholeWord) {
  // The rule drops what `$2` matched, so it has to find where `$1` ends.
  constexpr std::string_view kSource = R"(
%%
^(a*b+)(c*|d) + s --> $1$0
)";

  CompiledAutomaton compiled;
  RuleCompileError err;
  ASSERT_TRUE(CompileAutomaton(kSource, compiled, err)) << err.Description();
  EXPECT_FALSE(compiled.rules[0].IsPassThrough());
}

}  // namespace
}  // namespace okeytre
