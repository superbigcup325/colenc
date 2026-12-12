# colenc — AGENTS.md

This is a [MoonBit](https://docs.moonbitlang.com) project.

colenc is a pure-MoonBit, zero-FFI **columnar encoding kernel** — the Parquet
page-level encoding family as a reusable, verifiable, pluggable library.
moonlake is its first consumer.

Read [`docs/ROADMAP.md`](docs/ROADMAP.md) first: it carries the design, the
milestone plan and the acceptance criteria this repo is built around.

## Status

Design settled; **P0 through P4 are complete in this package**. Every v1
encoding family is in place: PLAIN, the RLE/bit-packed hybrid, dictionary, the
delta family, BYTE_STREAM_SPLIT and FSST, with E1 to E6 byte-identical to the
reference and E7 measured by round trip plus the scoreboard (no Parquet-native
FSST exists). CI runs the three-backend test matrix plus the harness jobs.
**P5 (moonlake) is merged on that project's `main`**. The
[roadmap](docs/ROADMAP.md) records release milestones. **Phase two has started**: E8 is a
Roaring bitmap index, byte-identical to CRoaring (judged by pyroaring, not
parquet-cpp), with its set operations and portable serialization in place, and
the `sketches` package carries HyperLogLog and t-digest with their contracts in
`docs/SKETCHES.md`.

## Layout

Published (tracked) today:

```
AGENTS.md  README.md  CHANGELOG.md  LICENSE
moon.mod                 module manifest
docs/ROADMAP.md          the public roadmap
types/                   neutral model: PhysicalType / Encoding / ColBuf / errors
primitives/              L1: varint / zigzag / bit packing / bit width
encoders/                L2: PLAIN, RLE hybrid, dictionary, delta family,
                         BYTE_STREAM_SPLIT, FSST and the Roaring bitmap
sketches/                approximate aggregations (HLL and t-digest), a separate
                         API because a sketch is not a page encoding
facade.mbt               L3: encode_column / decode_column dispatch
harness/                 acceptance rig (repository only, excluded from the package)
.githooks/               pre-commit gate
.github/workflows/       CI gate
.gitignore .moonignore .gitattributes
```

Further encoders land as files under `encoders/`, each with its own tests and
its branch in `facade.mbt`.

- MoonBit packages are organized per directory, one `moon.pkg` each; `moon.mod`
  at the top level
- Blackbox tests are `*_test.mbt`, whitebox tests `*_wbtest.mbt`
- Adding an encoding family touches four places: a new file + its tests + the
  `Encoding` branch in `facade` + a row in the README table

## Tooling

- `moon check` / `moon test` / `moon fmt` / `moon info` / `moon run`
- Whitebox tests are `*_wbtest.mbt`, blackbox tests `*_test.mbt`; blackbox
  tests refer to the package under test by alias (`@primitives.bit_pack`), and
  test-only imports live in a `for "test"` block in `moon.pkg`
- Acceptance rig (repository-only, see `harness/README.md`):
  `python3 harness/make_refs.py [--check]` regenerates or verifies the fixtures,
  `python3 harness/extract_pages.py <parquet> --out <dir>` carves pages,
  `python3 harness/diff_bytes.py ours.bin ref.bin` reports the first divergence,
  `harness/duck_read.sh <parquet> [--values ref.bin]` runs both judges,
  `python3 harness/check_rle.py` byte-diffs the hybrid encoder,
  `python3 harness/check_dict.py` byte-diffs dictionary encoding,
  `python3 harness/check_delta.py` byte-diffs the delta family,
  `python3 harness/check_bss.py` byte-diffs BYTE_STREAM_SPLIT,
  `python3 harness/check_fsst.py` round-trips FSST and prints its ratio,
  `python3 harness/make_roaring_cases.py [--check]` regenerates or verifies the
  bitmap cases and asserts each one still exercises its container shape,
  `python3 harness/check_roaring.py` byte-diffs the bitmap in both container
  modes,
  `python3 harness/check_roaring_ops.py` checks the operation sequences that
  have no reference bytes (round trip, container legality as parsed back, and
  operand independence),
  `harness/check_container.sh` proves the container path end to end,
  `python3 harness/check_hll.py` runs the four acceptance groups the sketch
  contract defines (error spread, merge algebra, serialization, boundaries),
  `python3 harness/check_tdigest.py` runs the quantile matrix and its three
  layers (structure, the reference comparison it reports, the absolute ceilings
  it gates on),
  `python3 harness/hll_state.py --binary <perf build>` measures what a grouped
  sketch keeps resident across group shapes, one isolated child per shape, with
  `--control` to hold a second build side by side and `--json-out` to record,
  `python3 harness/check_consumer.py` runs a consumer against the unpacked
  release archive on all three backends with a fresh `MOON_HOME` (add
  `--registry-version X.Y.Z` after a publish)
- Throughput has two rigs: `python3 harness/scoreboard.py` regenerates
  `docs/scoreboard.md` from `harness/bench` (native and wasm-gc, median of three
  rounds per phase — one round of the same binary swings by 10-20% on the small
  cases, so toolchain comparisons go through medians), while
  `moon run --target native --release harness/perf` reports medians and spreads
  for the primitives, dataset variants and candidate rewrites; `-- candidates`
  runs only the A/B section, `-- roaring` only the bitmap cases, `-- search`
  only the key-search spellings
- `moon run harness/writer_min -- <out.parquet>` writes the minimal container
- **Before committing**, run the quartet:
  `moon info && moon fmt && moon check --deny-warn && moon test`
- `.githooks/pre-commit` enforces the non-mutating half of that gate
  (`moon check --deny-warn`, `moon fmt --check`); enable it once per clone with
  `git config core.hooksPath .githooks`. CI (`.github/workflows/ci.yml`) runs the
  same gate plus the test matrix on all three backends (wasm-gc, native, js).
- Backend differences must be tested explicitly: the default local target does
  not cover native, so anything touching bytes or buffers needs
  `moon test --target native`

## Coding convention

- Block style, blocks separated by `///|`
- Hot loops stay bounds-checked: the length precondition is checked once at
  the top of the function, then the loop indexes normally. Measured on this
  toolchain, `unsafe_get` in the bit unpacker is **not** faster (within noise,
  and slower at some widths), so the checked form stays — see Known Pitfalls.
  Reading *bytes* is the exception: once the range is validated, a body is read
  with the toolchain's bulk loads (`unsafe_read_uint16_le` /
  `unsafe_read_uint32_le` / `unsafe_read_uint64_le`), which are intrinsics that
  replace a byte-at-a-time assembly — see Known Pitfalls
- Everything little-endian; no platform branches; no FFI
- Decoding errors are typed errors carrying an offset ("byte N, item M"), never
  a panic

## Hard rules (read before touching code)

1. **Zero FFI**: no C/C++/Rust bindings; DuckDB is a **test-time judge** only,
   never in the runtime
2. **Zero runtime dependencies**: the library itself depends on no third-party
   package (test-time `moonbitlang/quickcheck` is fine). `moonbitlang/x` is
   declared for `harness/writer_min` only: no library package may import it,
   and `harness/` is excluded from the release archive
3. **Not in scope**: byte-stream compression (DEFLATE / ZSTD / Snappy / Brotli /
   LZ4), full nested-type levels, and a public Parquet-container API — all v1
   boundaries, see `docs/ROADMAP.md` §6
4. **Criteria must not be weakened**: a new encoding passes all three layers
   (round-trip + byte diff + container interop); if it cannot, demote it to the
   roadmap and say so in the README — never pass it silently, never move the
   goalposts to fit an implementation
5. **Choice bits must match the reference implementation** (RLE's run-selection
   heuristic, the dictionary threshold and bit-width derivation, DELTA's block
   128 / miniblock 4) — if they drift, byte diffing becomes meaningless
6. **Don't change criteria definitions unilaterally**; when genuinely needed,
   record the decision (who decided, why) before implementing
7. **The acceptance rig is the foundation**: do not pile encodings on top until
   P0 passes (see `docs/ROADMAP.md` §3)

## Keeping the published tree clean

This repository is public: everything tracked here is readable by anyone, and
tracked documents ship in the release archive.

- Write tracked documents and comments in **English**
- Keep local-only working material under a dot-prefixed directory, where it is
  neither tracked nor packaged; never reference such material from a tracked
  file (a cloner will not have it)
- `.gitignore` / `.moonignore` carry only build residue and test data. Git's
  `.git/info/exclude` is never consulted when packaging, so it is not a
  secrecy layer
- Before pushing or publishing, read the archive contents with
  `moon package --list` and confirm nothing local-only is in it

## Known Pitfalls

Before changing encodings, fixtures, readers, writers or compatibility behavior, check the relevant entries in [Known pitfalls](docs/known-pitfalls.md).

## Command reference

```bash
moon version              # toolchain self-check
moon check                # type-check
moon test                 # test suite
moon test --target native # required for backend-differing paths
moon info && moon fmt     # refresh interfaces, format

# pre-commit gate
moon info && moon fmt && moon check --deny-warn && moon test
```

The acceptance rig's Python side lives in `harness/` in the source repository
(excluded from the published package); its setup, commands and the fixture
contract are documented in `harness/README.md`.
