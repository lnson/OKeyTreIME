// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Minimal ambient declarations for Node.js built-ins used exclusively by
// `ime-controller_test.ts`, avoiding external `@types/node` dependencies.

declare var process: {
  readonly env: Record<string, string | undefined>;
};

declare module "node:assert/strict" {
  const assert: {
    equal<T>(actual: T, expected: T, message?: string): void;
    deepEqual<T>(actual: T, expected: T, message?: string): void;
    ok(value: unknown, message?: string): asserts value;
  };
  export default assert;
}

declare module "node:fs/promises" {
  function readFile(path: string): Promise<Uint8Array<ArrayBuffer>>;
  const fs: {
    readFile: typeof readFile;
  };
  export default fs;
  export { readFile };
}

declare module "node:path" {
  function dirname(p: string): string;
  function resolve(...paths: string[]): string;
  const path: {
    dirname: typeof dirname;
    resolve: typeof resolve;
  };
  export default path;
  export { dirname, resolve };
}

declare module "node:test" {
  type TestFn = () => void | Promise<void>;
  function test(name: string, fn: TestFn): Promise<void>;
  export default test;
  export { test };
}

declare module "node:url" {
  export function fileURLToPath(url: string | URL): string;
}
