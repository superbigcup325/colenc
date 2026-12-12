# Changelog

All notable changes to this project are documented in this file. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.1] - Unreleased

### Fixed

- RLE now writes the correct unsigned header for a repeated run of 2^30
  through 2^31 − 1 values. Both hybrid readers reject zero-length runs and
  check the remaining bytes before reading a repeated value.
- Bit unpacking at widths 57 through 63 uses a byte offset. Callers that
  raise `max_values` can read past the 2^31-bit boundary.
- The Roaring reader checks all four bytes of the no-run cookie. A damaged
  upper half previously allowed an invalid bitmap header to pass. The reader
  also accepts a run cookie with all container flags clear, a second legal
  representation for a bitmap containing only array or bitmap containers.
- PLAIN byte-array, FSST and Roaring readers also compare field sizes with
  the bytes remaining, so a truncated field near the Int32 offset limit
  raises the normal typed error.

### Changed

- CI pins the compiler and core to `1.0.0-rc2+ca74ebe6d` and checks the
  `0.1.20261207` CLI and runner. Since the published 0.2.0 archive, the
  harness dependency has moved to `moonbitlang/x@0.5.9` and the property
  tests to `moonbitlang/quickcheck@0.15.1`.

## [0.2.0] - 2026-11-25

### Migration

- Pass `max_values` explicitly when decoding over 2^24 values in a single
  page through a decoder that accepts this option. The packed Roaring readers
  take an `Int64` limit and the column decoders take an `Int32` limit.
- Use `decode_roaring` to expand a bitmap whose expected cardinality is
  unknown. `decode_roaring_column` requires a non-negative expected count.
- Wrap decoder calls in a positional closure when assigning them to an
  existing positional function type. Direct calls can omit `max_values`.

### Added

- `primitives.DEFAULT_MAX_VALUES` and an optional `max_values` ceiling on
  `bit_unpack`. A width of zero needs no bytes at all, so the length check
  derives a requirement of zero and admits every count: `bit_unpack(b"", 0,
  2^31 - 1)` asked for 16 GiB, and under a memory limit the native process died
  inside `moonbit_malloc_array` instead of raising. The ceiling is checked with
  the other arguments, before the allocation, and answers
  `PrimitivesError::TooManyValues(count, limit)`. It is a second constant rather
  than a reference to `types.DEFAULT_MAX_VALUES` because `types` declares no
  imports on purpose; the two values have to move together.

- `EncodingError::TooManyValues(count, limit)` and an optional `max_values`
  ceiling on `decode_column` and on the decoders that size their output from the
  value count alone (`decode_rle_hybrid`, `decode_bool_rle`, both
  `DELTA_BINARY_PACKED` decoders, the two delta byte-array decoders and
  `decode_dictionary`), defaulting to `types.DEFAULT_MAX_VALUES` (2^24). A page
  header supplies that count, and a hybrid stream at bit width zero, a delta
  block whose deltas are all zero and a dictionary repeat run each describe
  2^31 - 1 values in a handful of bytes, so no input check can reject the count
  while the decoder still has to allocate the output: 16 GiB of `Int64`, and on
  wasm-gc the request traps the process instead of raising. The ceiling caps a
  single count-sized `Int64` array at 128 MiB and answers with a typed error
  above the ceiling. Decoding can also allocate scratch and byte payloads. Pass
  a larger `max_values` when a caller decodes more values in one page.

- An optional `max_values` ceiling on `RoaringBitmap::from_bytes`,
  `from_bytes_with_consumed`, `decode_roaring` and `decode_roaring_column`,
  defaulting to `types.DEFAULT_MAX_VALUES`. A legal run pair describes 65,536
  ids in six bytes. A 29 KB bitmap with 134,217,728 ids expands to 512 MiB of
  `Int32` elements. The reader sums the container cardinalities before
  parsing their bodies. The bitmap readers take an `Int64` ceiling to support
  a packed set containing all 2^31 supported ids. The column decoders take an
  `Int32` ceiling.
- `RoaringBitmap::cardinality_wide`, the same count in `Int64`, for the one set
  size `cardinality()` cannot report: the id domain is `0 .. 2^31 - 1`, so a set
  of every possible id holds 2^31 of them and overflows an `Int32`.

### Fixed

- t-digest compression and scalar and batch quantile queries handle finite
  inputs whose weighted sums or distances overflow a `Double`. Compression
  recomputes the affected centroid with a weighted blend and keeps its mean
  within the input range, including repeated fractional values. Interpolation
  scales the endpoints before adding them when their distance overflows and
  returns the right centroid's mean directly at its exact rank. Merging two
  digests whose combined count would be infinite raises `InvalidArgument`.

- `decode_delta_length_byte_array` and `decode_delta_byte_array` read their
  second stream from the wrong byte when the caller asked for fewer values than
  the stream declares. Both streams are sized by the header's count, while the
  value decoders stop at the end of the block that produced the values asked
  for, so the recorded consumed length is the stream's end only when the two
  counts are equal. On a 1000-value DELTA_LENGTH column, `count = 2` returned
  `b"\x0f"` and `b"\x04\x04"` instead of `b"a"` and `b"aa"` with no error at
  all, and DELTA_BYTE_ARRAY answered `InvalidCount(13)` for `count = 0`. Both
  now measure their streams at the declared count — with `delta_probe`'s walk,
  which now returns where the stream ends — and a prefix decode returns the
  correct values (regression test: both families, counts 0/1/2/50/128/500/999
  on a 1000-value column that spans several delta blocks).
- The DELTA readers accept arbitrary width bytes for unused miniblocks in the
  last block. Those entries have no bodies. The byte-array readers use this
  rule to locate their following streams. `decode_delta_byte_array` also
  rejects a page whose prefix and suffix streams declare different counts.
- `TDigest::from_bytes` accepted a centroid count whose high bit is set. The
  format's count is a u32 and the reader assembled it into an `Int32`, so `2^31`
  came back negative, which is under the `count > 2k + 1` ceiling; `23 + count *
  16` then wrapped to 23, which a 23-byte frame matched exactly. The reader
  returned a digest with `has_values` and no centroids, and `quantile` indexed
  `weights[-1]` — a process abort (native `SIGABRT`, a wasm-gc trap), not a typed
  error. The count is checked for sign and for the ceiling before computing
  the centroid body length, a weight *sum* that
  overflows to an infinity is refused, and `quantile`/`quantiles` report
  `Incomplete` for a digest with values but no centroids instead of indexing an
  empty array. The regression test drives every high nibble of the count.
- `decode_delta_length_byte_array` validates the whole suffix span before it
  allocates the value array. It sized the array from the count and then checked
  each suffix inside the build loop, so a 12-byte body that claimed the ceiling
  reached 200 MB before the first short suffix was reported as `Truncated`; its
  sibling `decode_delta_byte_array` already had the right order.
- `decode_fsst` refuses a symbol longer than `FSST_MAX_SYMBOL_LENGTH` (8). The
  frame carries the length in one byte and the reader accepted up to 255, so a
  frame no writer can produce made one code byte expand 254x (100 KB of body
  into a 25 MB value).
- `decode_roaring_column` judges a negative `count` like the other decoders
  (`InvalidCount`). Use `encoders.decode_roaring` to read a set without an
  expected count. The facade checks the parsed cardinality before expanding the
  ids and both entry points return the expanded array directly.
- `types.DEFAULT_MAX_VALUES` documents that the ceiling applies to individual
  count-sized arrays. `types.PREVALIDATE_ABOVE` documents the strict `>`
  comparison. `encoders.read_u32_le` documents its bounds precondition.
- `delta_probe` charged a miniblock `floor(miniblock_size * width / 8)` bytes
  while the decode loop handed the same slice to `bit_unpack`, which needs
  `ceil(take * width / 8)`. The two agree only when a miniblock's payload is a
  whole number of bytes, and a take shorter than the miniblock hides the
  difference: with `block_size = 12, miniblocks = 1`, width 1 and a count of 13
  the take is the whole miniblock, and the validation pass accepted a stream the
  decode then refused with `need 2, available 1` — after the output had been
  allocated, which is the case the pass exists to remove. Both readers now
  refuse such a miniblock with `Corrupt` before it is unpacked, whatever the
  take, because the format defines a miniblock's payload as
  `miniblock_size * width / 8` bytes and that is only a whole number when the
  size is a multiple of eight. This is the one narrowing in the change: a
  header whose miniblock size is not a multiple of eight used to decode when the
  take happened to fit the floor charge, and is refused now. No conforming
  writer produces one — the Parquet spec requires the miniblock size to be a
  multiple of 32, and parquet-cpp writes 32 or 64 — so every reference byte diff
  still matches.
- `bit_unpack` judges its `max_values` ceiling with the other arguments, before
  it derives the byte requirement, so a count above the ceiling answers
  `TooManyValues` instead of `Truncated`. The decoders forward their own ceiling
  into it (`HybridWalk` carries it): with the primitive's default the per-run
  unpack would have refused a count the caller had explicitly allowed, and the
  decoder's catch-all would have reported that as a truncated stream.
- `decode_dictionary` judges the physical type and the count ceiling before the
  index stream. The type used to be the last arm of the `match`, which was only
  correct while the index walk was lazy; once the walk became unconditional a
  `Bool` call answered `stream ended after N values` for a short stream and the
  type mismatch only for a sound one. `decode_bool_rle` gets the same ordering,
  where a hostile 4-byte length prefix used to outrank the ceiling, so the same
  call no longer reports a different first error depending on the bytes.
### Changed

- Direct calls to decoders with a new `max_values~` parameter can omit it.
  Code that passes one of these decoders as a positional function value should
  use a closure, for example
  `let read_bitmap = data => @colenc_encoders.RoaringBitmap::from_bytes(data)`.

- The RLE hybrid's literal-run guard answers `Corrupt` instead of
  `Truncated(need = 2^31 - 1)` when a run declares more values than a page can
  hold. No input can satisfy such a run, so the old class invited a caller to
  retry with more bytes, and its `need` field carried a value count where every
  other truncated report carries a byte count. The repeat guard already answered
  `Corrupt`, and both copies of the walk (the decode loop and the
  pre-validation pass) now agree on it; the pinned test covers both run shapes
  and both copies.

- `decode_delta_byte_array` keeps the suffix bytes as views into the input and
  builds each value with one allocation at its exact size, instead of decoding
  the suffix stream into a fresh `Bytes` per value and copying it again into
  the returned value. Decoded values, consumed lengths and typed errors are
  unchanged, the encoder and its reference bytes are untouched. On
  `harness/perf -- delta`, shared-prefix decode went from 15.25 to 5.62 ms
  native (-63.1%) and 21.22 to 12.52 ms wasm-gc (-41.0%), with the
  DELTA_LENGTH_BYTE_ARRAY control within 2%.
- `decode_rle_hybrid` allocates its output at the exact count and writes by
  index instead of pushing one value at a time from an empty array, which drops
  the geometric growth and the per-value push. Decoded values, consumed lengths
  and typed errors are unchanged, and the encoder and its reference bytes are
  untouched. The path is shared by dictionary indices, RLE-encoded booleans and
  the V1 level sections, so on `harness/perf -- families` three decoders moved
  at once: boolean RLE 1029.9 to 736.2 us native (-28.5%) and 4460.5 to
  3054.9 us wasm-gc (-31.5%); dictionary decode of 500k Int32 values 1374.7 to
  1109.0 us native (-19.3%) and 5712.9 to 4195.2 us wasm-gc (-26.6%); dictionary
  decode of 200k strings 1047.3 to 913.5 us native (-12.8%) and 3640.4 to
  2882.6 us wasm-gc (-20.8%).
- Every decoder whose count is known before its loop now allocates its output
  once instead of pushing into an empty array: the PLAIN byte-array decoder, the
  two delta byte-array decoders, the two FSST value arrays, the dictionary
  lookups and the four dictionary lookups over numeric types. Pointer arrays
  take `Array::make(count, b"")` because an uninitialised slot would hand the
  collector a reference that was never written; the numeric lookups take
  `Array::unsafe_make_uninit(count)` because the creating loop writes every
  slot. Decoded values, consumed lengths and typed errors are unchanged and the
  encoders and their reference bytes are untouched. On `harness/perf --
  families`, string dictionary decode went 912.9 to 703.4 us native (-22.9%)
  and 2888.0 to 2112.6 us wasm-gc (-26.8%); PLAIN string decode 4063.1 to
  3618.2 us native (-11.0%) and 4663.0 to 3402.4 us wasm-gc (-27.0%);
  DELTA_LENGTH_BYTE_ARRAY string decode 4343.9 to 4048.6 us native (-6.8%) and
  6254.2 to 4281.1 us wasm-gc (-31.5%); Int32 dictionary decode 1135.2 to
  975.3 us native (-14.1%).
- `decode_dictionary` looks each index up inside the run walk instead of
  decoding the index stream into a `count`-sized `Array[Int64]` and walking that
  array again. The run walker is now a type of its own (`HybridWalk` /
  `HybridRun`) that `decode_rle_hybrid` also loops over, so the two decoders
  cannot drift apart. Decoded values, consumed lengths and typed errors are
  unchanged and no encoder is touched. On `harness/perf -- families`, wasm-gc
  dictionary decode went 4052.3 to 3317.4 us for 500k Int32 values (-18.1%) and
  2110.9 to 1973.4 us for 200k strings (-6.5%), and `harness/bench` agrees
  (+12.6% and +7.3% MB/s). Native did not move beyond the rigs' swing: the two
  rigs disagree in sign there, so it is recorded as unresolved rather than as a
  win.
- `decode_delta_int64` and `decode_delta_int32` allocate their output once at
  the caller's count and write by index instead of pushing one value at a time
  from an empty array, and the three `bit_unpack` unpackers no longer zero-fill
  arrays their loops overwrite. Decoded values, consumed lengths and typed
  errors are unchanged, and the encoders and their reference bytes are
  untouched. On `harness/perf -- families`, native: int64 monotonic delta decode
  1008.0 to 502.9 us (-50.1%), int32 low-cardinality delta 1571.6 to 1005.2 us
  (-36.0%), int32 random delta 2331.2 to 1770.6 us (-24.0%), DELTA_BYTE_ARRAY of
  200k shared-prefix strings -9.3%, DELTA_LENGTH_BYTE_ARRAY -5.7%, boolean RLE
  -2.6%; wasm-gc -50.6%, -35.7%, -24.1%, -14.4%, -18.1% and -6.4%, with
  `harness/bench` agreeing in sign and magnitude.

### Fixed

- Every public decoder validates the value count and the lengths it reads before
  it sizes an allocation from them or computes an offset with them, so a
  malformed page raises a typed error instead of panicking, reading out of
  bounds, or allocating from a header field. The reachable holes were `Int32`
  wrap-around in `count * k` and `offset + length` (PLAIN booleans and byte
  arrays, both BYTE_STREAM_SPLIT decoders, the RLE hybrid's run byte count, the
  delta miniblock width table and byte count, both FSST framings, the roaring
  container tables), a width-zero hybrid run that declared values without
  carrying a byte, a repeat count and a roaring run length that truncated
  through an `Int32` conversion, and counts taken from a frame header before the
  first per-value length was read. No encoded byte changes: the RLE, dictionary,
  delta, BYTE_STREAM_SPLIT, FSST and both roaring fixtures still match. Thirteen
  new tests feed the hostile count or length with a handful of bytes and assert
  the typed error; each one fails with the fix reverted. One residual is
  documented rather than fixed: `decode_rle_hybrid`, both DELTA_BINARY_PACKED
  decoders and the dictionary index decoders still size their output from the
  caller's count, which a valid stream can make large in a few bytes.
- The decoders that size an output from the value count walk the stream once
  without unpacking before they allocate when the count is above
  `PREVALIDATE_ABOVE` (2^20), so a body that claims the count and ends short is
  refused without paying for the output first (`hybrid_produced` behind
  `decode_rle_hybrid` and `decode_bool_rle`, `delta_probe` behind both
  `DELTA_BINARY_PACKED` decoders). A four-byte body claiming 2^24 values needed
  192 MiB of address space before and now runs in the runtime's 48 MiB floor;
  the delta header is 192 -> 48 MiB and the dictionary index stream 128 -> 48
  MiB. The pass is a second copy of the run and block walk rather than a shared
  one, and it is gated, both because the measurement said so: unconditional it
  cost +17% to +27% of delta decode, and a shared walk cost a further 3.8% to
  7.1% with the pass switched off. `decode_dictionary` validates its index
  stream unconditionally, which also fixes the order it reports errors in
  (arguments, index stream, dictionary page, lookups). Decoded values, consumed
  lengths and encoded bytes are unchanged.
- A value count above `DEFAULT_MAX_VALUES` (2^24) is refused by the decoders
  listed under Added instead of being decoded. Every count at or below the
  ceiling behaves exactly as before, and no encoded byte changes.
- A check only holds if it runs before the allocation it protects. The RLE
  hybrid decoder sized its output from the caller's count *before* the walk
  validated that count, so a negative `num_values` reached
  `Array::unsafe_make_uninit(-1)` and aborted the process instead of raising
  `InvalidCount`; the path is reachable through `decode_column` with `RLE` on
  `BOOLEAN`, and the test that walks every family had no RLE row, which is how
  the earlier sweep missed it. `decode_fsst` accepted a negative offset and
  indexed `data[-1]`; it is rejected the way the RLE and delta decoders reject
  it. `primitives.bit_unpack` still derived `ceil(bit_width * count / 8)` in
  `Int32`, so width 64 with 2^26 values wrapped to zero, passed the length
  check, and read past an empty buffer after allocating 512 MB; the requirement
  is derived in 64 bits and the reported one saturates. `read_delta_header`
  narrowed each `u64` field with `to_int`, so a header declaring 2^32 + 3 values
  decoded as 3 and the error said `have 3` rather than refusing the header; a
  field wider than `Int32` is `Corrupt` now. No encoded byte changes: the RLE,
  dictionary, delta and BYTE_STREAM_SPLIT fixtures still match byte for byte.
  Six guards that no test could fail were also covered: a repeated run longer
  than the requested count, both `Int32` delta block guards, the fused
  dictionary walk's `INT64`/`FLOAT`/`DOUBLE` repeated-run branches (each has its
  own copy of the write loop), and the facade's `DELTA_LENGTH` decode branch,
  which shares a signature with `DELTA_BYTE_ARRAY` and could be swapped with the
  whole suite and CI green.

## [0.1.4] - 2026-11-08

### Added

- `HllSketch::add_int32_batch`, `add_int64_batch`, `add_float_batch`,
  `add_double_batch` and `add_bool_batch` accept an `ArrayView` of values. A
  batch is exactly the corresponding sequence of single updates, so registers,
  estimates and bytes are identical; it keeps a caller's hot loop inside the
  package. On native release, the same precomputed array of 1,000,000 `Int64`
  values took 4.77 ms through single calls and 4.19 ms through the batch over
  five runs (-12.1%). The other types share the same loop shape, but the
  performance number was measured for `Int64` only.
- `TDigest::quantiles(qs)` returns several quantiles in input order over one
  finalized digest. It validates q before reading state, supports duplicates
  and unsorted q, and keeps `quantile`'s extremes and interpolation. Native
  release, medians of five same-binary runs: 99 scalar queries 2.66 us, the
  batch 1.09 us (-59.0%).

### Changed

- `HllSketch` hashes typed values directly from their canonical little-endian bit
  pattern instead of allocating an eight-byte scratch array and copying bytes into
  it on every update. The hash, rank rule, estimator, merge law, public interface
  and v1 serialized bytes are unchanged. Native release, medians of three
  alternating baseline/candidate runs on laptop (each case already a median of
  seven batches): 1,000,000 `Int64` updates in one group 20.34 to 7.26 ms
  (-64.3%), and 1,000 groups of 1,000 updates 50.70 to 35.75 ms (-29.5%).
  Estimate, merge, `to_bytes` and `from_bytes` moved within 1%, which is the
  run-to-run spread on that host. `harness/perf hll` reproduces the cases.
- HLL rank computation now uses the toolchain's `UInt64::clz`, and `2^-rank` is
  built directly from IEEE-754 exponent bits instead of a per-register halving
  loop. Registers, estimates and bytes are unchanged. Against the preceding
  typed-hash commit, three alternating runs put one group of 1,000,000 updates
  at 7.14 to 4.16 ms (-41.8%), 1,000 groups of 1,000 updates at 34.23 to
  21.32 ms (-37.7%), and a full-sketch estimate at 123.7 to 7.8 us (-93.7%);
  merge and serialization stayed within 1%.
- Against `main`, with the whole branch in one binary and three alternating
  native-release runs on the same host: 1,000,000 `Int64` updates in one group
  went from 20.14 to 3.93 ms (-80.5%), 1,000 groups of 1,000 updates from 48.41
  to 21.69 ms (-55.2%), and a full-sketch estimate from 134.8 to 7.9 us
  (-94.2%). Merge and serialization stayed within 2%.
- `RoaringBitmap::ids_after` starts an array container at its first value when a
  batch enters it at low zero, instead of binary-searching a lower bound that is
  already zero. The stateless cursor, batch semantics and portable bytes are
  unchanged. Native release A/B over three alternating runs: full batched
  iteration of one million sparse ids 1.12 to 0.914 ms (-18.4%), and the first
  4096-id batch 4.4 to 3.6 us. Dense bitmap and run iteration stayed within
  2%, and the sparse batch is now faster than the 1.01 ms `to_array` control.
- `HllSketch::from_bytes` now collects sparse entries during the first validated
  pass and stops collecting once the promotion limit is passed, instead of
  re-reading the whole register array for a sparse result. Three alternating
  native-release runs put sparse `from_bytes` at 16.1 to 12.2 us (-24.2%) and
  dense `from_bytes` at 9.9 to 8.1 us; the 128-entry promotion boundary retains
  the same representation and bytes. A linear-search candidate for small sparse
  states was measured and rejected: it won 3.3% on 1,000 groups of 20 values
  while regressing the 1,000 x 1,000 grouped case by 2.7%, beyond its spread.
- Two further candidates were measured and closed as negative results. Holding
  FSST symbol bytes as views instead of owning `Bytes` gave no decode win and
  regressed several cases by 1 to 4%, so model reuse remains the supported
  amortization path; low-cardinality batches still go from 42.0 to 3.0 us with a
  reused model. Writing DELTA_BYTE_ARRAY suffixes into one body buffer cut the
  target encode from 9.16 to 5.80 ms (-36.7%) over five alternating narrow runs,
  but the unchanged DELTA_LENGTH_BYTE_ARRAY encode regressed from 2.78 to
  2.97 ms (+6.9%), beyond spread, so the production encoder was left untouched.
  `harness/perf families` and `harness/perf delta` now isolate those controls.
- Verified against the toolchain MoonBit publishes today, `moon 0.1.20261104`
  (`moonc v0.10.20+65efd5b93`, `moonrun 0.1.20261104`): `moon check
  --deny-warn`, `moon fmt --check` and `moon info` are clean, 185 tests pass on
  native, wasm-gc and js, every fixture manifest reproduces and every byte diff
  still matches, container interop, both sketch suites and the archive consumer
  pass, `examples/encode_demo` prints the documented shape, and the package
  archive still carries 68 files with no local-only path. No source, manifest or
  dependency change was needed. 0.1.3 was verified on `0.1.20261023` and 0.1.2 on
  `0.1.20261016`; a toolchain older than the last verified release is untested.

## [0.1.3] - 2026-10-26

### Changed

- `HllSketch` keeps its registers in whichever of two states is cheaper: the dense
  array of `m` bytes, or a sorted array of the live entries (one word each, the
  bucket index above the six-bit rank). A sketch starts sparse and promotes to
  dense once it carries more than `min(128, m / 8)` live registers — 128 at the
  default precision, 64 at precision 9, and never below precision 9, where the
  dense array is small enough that a second state would only add work. Nothing
  observable moves: the v1 serialized stream is the register vector, so the pinned
  bytes and their checksum are identical and `from_bytes` rebuilds whichever state
  the contents justify; the hash, the rank update, the estimator, the merge law
  and the public interface are unchanged, and so is every stored sketch. What
  changes is the resident cost of one sketch per group, which is what a grouped
  aggregate pays: 1000 groups of 10 distinct values drop from 24.5 MB to 12.6 MB
  of peak RSS, 20000 groups of 10 from 404.9 MB to 12.6 MB, and 50000 groups of 10
  from 992.4 MB to 12.6 MB, while the update of 1000 groups that each promote
  costs 23.3% more and a merge, `to_bytes` or a dense update are within noise of
  where they were (native release; the matrix and the operation deltas are in
  `docs/SKETCHES.md`, measured by the new `harness/hll_state.py`)

## [0.1.2] - 2026-10-26

### Migration from 0.1.1

Two changes are observable to code written against 0.1.1; serialized formats
(page encodings, Roaring, HLL, t-digest and FSST frames) are unchanged. They ship
in a 0.1.x release by the maintainer's decision, so a consumer that pins 0.1.1
and upgrades should apply the two items below.

- `encode_column` and `decode_column` refuse `Encoding::Roaring` with
  `Unsupported`. Use `encode_roaring_column` and `decode_roaring_column`, which
  take the same arguments and produce the same payload.
- `HllSketch::registers()` returns a snapshot taken at the call, not a live view
  of the sketch, and costs O(register_count) per call. Re-read it after updates,
  or use `HllSketch::register(index)` to read one rank without copying.

Everything else listed below is additive or an internal speedup with identical
output.

### Added

- `FsstModel`, `FsstModel::train` and `encode_fsst_with` separate training the
  FSST symbol table from encoding with it, so one table can encode many batches.
  `encode_fsst` output is unchanged: it trains a model on its own batch and
  encodes with it. The frame is the same and every batch still carries its table,
  so `decode_fsst` and old frames are unaffected. Training is most of a small
  batch's cost (36.6 of 39.5 us at 100 low-cardinality values, native release);
  encoding a held-out batch with a reused model took 28.5 ns per value there
  against 395 ns, with the same bytes. Across the measured shapes and sizes a
  reused model encoded 2.7 to 41 times faster per value, while the compressed
  size of a held-out batch ranged from 14% smaller to 7.0% larger depending on
  how well the training batch matched it.
- `RoaringBitmap::intersection_cardinality`, `RoaringBitmap::intersects` and
  `RoaringBitmap::ids_after`. The first two answer how many ids two bitmaps share
  and whether they share any without building the intersection, and `intersects`
  stops at the first shared id. `ids_after(after, limit)` returns up to `limit`
  ascending ids greater than `after` (start with `-1L`, continue from the last id
  returned; a short batch means the bitmap is exhausted) and keeps no state, so a
  changing bitmap cannot invalidate it. Portable bytes and existing operations are
  unchanged.
- `HllSketch::register(index)` reads one register's rank without copying and
  reports an out-of-range index as `OutOfRange`.

### Changed

- t-digest compression sorts only the raw buffer and merges it with the already
  ordered centroids instead of sorting every `(mean, weight)` tuple, and
  computes each centroid's lower scale value once. The centroid list is the same
  one the tuple sort produced, so serialized bytes, extremes and accuracy are
  unchanged. Native release, medians of three: 1M updates 88.5 to 51.9 ms, merge
  3.7 to 2.5 us.
- HyperLogLog registers are held as bytes. A precision-14 sketch carries 16 KiB
  of register state instead of 64 KiB; the hash, rank rule, estimator and the v1
  serialized bytes are unchanged. `HllSketch::registers()` keeps its type but
  now returns a snapshot built per call rather than a non-copying view of the
  live state; use `register(index)` to read ranks without that cost. Measured on
  native release (medians of three): 1000 groups of 1000 values 40.7 to 36.0 ms,
  `from_bytes` 10.5 to 7.4 us, `to_bytes` 7.3 to 5.9 us, and peak RSS of that
  grouped state 96.7 to 25.0 MB.
- Fixed-width PLAIN decoding reads one word per value and checks the count
  against the view length without multiplying first, so a count near 2^29 can no
  longer wrap the size check. Native release, 500k values: Int64 1991 to 236 us,
  Int32 666 to 152 us.
- Dictionary encoding stops as soon as the dictionary would pass
  `max_dictionary_bytes` instead of building it in full and comparing afterwards.
  Accepted dictionaries are byte-identical; refused columns return `None` sooner
  (500k distinct Int32 values 59.8 to 24.7 ms).

- The set encoding left the generic dispatch. `encode_column` and
  `decode_column` now refuse `Encoding::Roaring` with `Unsupported` instead of
  routing to the bitmap; `encode_roaring_column` and `decode_roaring_column`
  carry that path, with the same payload, the same errors and the same
  cardinality check. Keeping the bitmap out of the shared entry points costs one
  branch and buys the call graph: a consumer that only ever passes PLAIN, RLE,
  DELTA, the length family, dictionary, BSS or FSST no longer links the 1,137
  lines behind Roaring, so dead-code elimination can drop them. Measured
  downstream, where a spill format calls `encode_column` / `decode_column` for
  page families: wide CSV scans returned from about 10% slower than before the
  bitmap existed to parity (rotating interleaved A/B, ten pairs a side) and the
  consumer binary shrank by 8,248 bytes. Migration: replace
  `encode_column(column, Roaring, out)` with `encode_roaring_column(column, out)`
  and `decode_column(data, Int32, Roaring, count)` with
  `decode_roaring_column(data, Int32, count)`

## [0.1.1] - 2026-10-25

### Added

- Roaring bitmap (E8, phase two): `RoaringBitmap` with `from_ids`, `add`,
  `contains`, `cardinality`, `union`, `intersect`, `run_optimize` and the
  portable serialization (`to_bytes` / `from_bytes`, plus the
  `from_bytes_with_consumed` form for a stream that carries several), and the
  column-shaped path through `Encoding::Roaring`
- The portable layout is byte-identical to CRoaring through pyroaring: array
  containers while a container holds at most 4096 ids and bitmaps above that,
  run containers only when `run_optimize` finds the run form strictly smaller,
  and the offset table written whenever no container is a run and only for four
  or more containers otherwise. Decoding accepts run containers either way
- Two new `EncodingError` variants carry the offset: `OutOfRange` for an id
  outside 0..2^31-1 and `Corrupt` for a malformed bitmap structure
- Harness: `make_roaring_cases.py` (twelve cases, each asserting that its
  reference output really contains the container shapes it names) plus
  `check_roaring.py`, `roaring_probe/`, and pyroaring pinned as the reference
  judge
- Harness: `check_roaring_ops.py` and `roaring_ops_probe/` judge the bitmap
  sequences a byte diff cannot — round trip, container legality re-derived from
  the bytes, operand independence — with the layout pinned separately as a
  regression net rather than as a criterion
- Archive consumer acceptance (`harness/check_consumer.py`, `harness/consumer/`):
  unpacks the release archive into a throwaway module whose only members are the
  archive and a consumer, then runs that consumer on native, wasm-gc and JS
  against a fresh `MOON_HOME`, so the published surface is exercised without the
  working checkout, a local dependency cache or the repository-only harness.
  `--registry-version` checks the registry copy after a publish

- HyperLogLog (`sketches`): `HllSketch` with precisions 4 through 16 (default
  14), a typed entry point per column type, `merge`, `estimate`, and a
  versioned serialization. The hash is MurmurHash3 x64 128 (lower half, seed 0)
  over each value's canonical little-endian bytes, so the registers and the
  serialized form are identical on native, wasm-gc and JS. The estimator is the
  classical one with the linear-counting and large-range corrections; no fitted
  bias tables. The contract, including what the criteria do *not* claim, is
  `docs/SKETCHES.md`
- Harness: `hll_probe/` drives the sketch from the rig, and `check_hll.py` runs
  the four acceptance groups — the error spread over twenty seeds against
  `1.04/sqrt(m)` (bounded from above, because linear counting beats the
  asymptotic bound below `2.5m`), merge as a register algebra, serialization
  with the malformed states rejected, and the boundaries. Apache DataSketches'
  `datasketches` is pinned as the outside opinion on the estimate
- t-digest (`sketches`): `TDigest` with k1 scaling at `k = 100`, a raw buffer of
  `8k` values, alternating-direction compression, exact extremes carried through
  the byte stream, and `quantile` interpolating between centroid positions. The
  contract is `docs/SKETCHES.md`; the acceptance rig is
  `harness/check_tdigest.py`, which runs 4 distributions × 3 input orders × 3
  sizes against exact sorted data and gates on the structural layer and the
  absolute ceilings (1% interior, 0.5% tails), reporting the comparison against
  Apache DataSketches' t-digest rather than gating on it
- `EncodingError::InvalidArgument(String)`: a NaN or an infinity has no rank, a
  quantile outside 0..1 has no answer, and two different compression parameters
  cannot be merged; each is now rejected with the reason spelled out

### Changed

- **A bitmap probe searches its key array branchlessly.** Every `contains` walked
  the sorted key array with a branch per step, and a probe's path is not
  predictable. Measured in the rig's new `-- search` section on a 32768-key
  array: the branchy lower bound 36.8 ns per probe, an unchecked spelling 35.6 ns
  (so the bounds check was never the cost), the branchless form 13.1 ns. Probes
  of up to eight keys go linear instead, and the build path keeps the branchy
  search, where ascending inserts make the branch predictable: the same rewrite
  measured 26% to 90% *slower* on `add`. Interleaved pairs on a quiet host:
  `contains` -53% on the sparse column, -49% on the 1M column, -57% on 4096
  containers, -46% on 32768 one-value containers, -44% on misses, and `add`
  unchanged within noise on every case
- **Bitmap set operations merge the shapes they are given.** `union` and
  `intersect` turned both operands into 1024-bitmap-word arrays, ORed or ANDed
  them, and then enumerated the result back into values — even when the result
  was going to stay a bitmap, so a dense container paid to mirror 60k values it
  discarded. Two sorted array containers now merge value by value, an array
  against a bitmap filters the array, and the word path decides the result shape
  by popcount instead of enumerating. Interleaved median-of-three pairs on a
  quiet host: an array-container union 4489 -> 174 us (68.5 -> 2.7 ns per id,
  -96%), the same call on bitmap containers 253 -> 15 us (0.42 -> 0.026 ns per
  id, -94%), the mixed shape -51% to -65%, and the run path -18% to -21% from
  the dropped enumeration. The container shapes, the byte stream and the
  reference diff are unchanged; the operation-sequence checks and both
  container-mode byte diffs pass on all three backends

- Container bodies are no longer zero-filled before they are overwritten: the
  reader and the sorted build create each array with `Array::unsafe_make_uninit`
  and write every slot in the loop that follows. Zeroing a container costs
  about 7.5 ns at 30 values and 186 ns at 8 KB, which is a pass nobody reads.
  On `harness/perf`, four interleaved pairs on a quiet host put the 1M-value
  sparse read at 1519 -> 1371 us (-9.8%), a sparse array container at
  -9.6%, a set of 32768 one-value containers at -7.3% and the sorted build at
  -1.9% to -5.7%; every path this does not touch stayed within +-1%
- `RoaringBitmap::from_ids` builds a sorted id column key run by key run instead
  of one `add` per id, and sizes both container arrays from the key span between
  the first and the last id rather than growing them one push at a time. On
  `harness/perf` the sorted build is 7.3x faster than the incremental path on
  the sparse column (3068 -> 344 us for 100k ids), and reserving the arrays
  takes a wide-key set (32768 one-value containers) down another 16%. The shape
  rule is unchanged: it reads the distinct count of the whole key run, and the
  output stays byte-identical to pyroaring on every boundary case
- Reading a bitmap back now loads each body with the widest bulk read the
  toolchain provides instead of assembling values byte by byte, and the card
  table's value is counted in that same walk rather than by a second pass: one
  `unsafe_read_uint64_le` per 64-bit word, one `unsafe_read_uint16_le` per
  16-bit value. Every body is still range-checked once before the loop, which
  is what makes the loads safe. Measured with `harness/perf` as interleaved
  median-of-three A/B pairs on the same machine (`from_bytes`): a dense bitmap
  container -67.5%, mixed shapes -65.0%, the sparse column -14.2%, a sparse
  array container -19.9%, a wide-key set -3.4%. On wasm-gc the same A/B is
  -40.2% dense, -40.7% sparse-array, -19.8% wide keys and -2.4% on the 1M
  column. In `docs/scoreboard.md` the sparse column is the row that moves most,
  and the 300k-id dense row now decodes at over a hundred gigabytes per second
- Serializing a bitmap now plans before it writes: one walk over the containers
  collects each card, each body size and the run flags, adds up the exact byte
  count, and the buffer is created at that size, so nothing is re-derived and
  nothing is regrown. Measured with `harness/perf` (median of 7, `to_bytes`):
  dense container -22.8%, a set of 32768 one-value containers -19.5%, mixed
  shapes -28.3%, a 1M-value sparse column -7.2%. The same A/B on wasm-gc, run
  with the same binary before and after the change, is -13.8% to -33.1%
- Reading a bitmap back no longer pays a `roaring_read_u16` call and a length
  check per value: the key/card table, the offset table and each container body
  are each validated once and then walked with cursor arithmetic. On
  `harness/perf` `from_bytes` drops 37.9% on the sparse column (324 -> 202 us)
  and 26.3% on a wide-key set, and the scoreboard's sparse decode row went from
  1089 to 1889 MB/s on that change alone
- The sorted build now counts the distinct values of a key run in the same walk
  that finds the run, instead of a second pass over the ids: on `harness/perf`
  `from_ids` drops 13.4% on the sparse column (314 -> 272 us), 9.4% on the dense
  one and 9.3% on a wide-key set. The serialization path was measured as well
  and left alone — the per-value buffer writes are already near the floor of
  `Buffer::write_byte`, and sizing the buffer exactly from a computed length
  helped the dense cases but cost 6.5% on a 32768-container set, so it is not
  there
- Verified against MoonBit toolchain `0.1.20261016`: the library output is
  unchanged (all five byte-diff harness checks still match the reference byte
  for byte, the fixture manifest is still reproducible, and the encoded sizes
  in the scoreboard are identical), and `docs/scoreboard.md` was regenerated on
  it
- `python3 harness/scoreboard.py` now reports the median of three rounds per
  phase instead of one round, and its header says how noisy a single round is:
  on the small cases the same binary swings by 10-20% run to run, which is
  enough to invent a 20% "regression" when comparing two toolchains
- `moonbitlang/x` 0.5.5 → 0.5.6 (the harness-only dependency)

### Fixed

- `RoaringBitmap::union` no longer shares a container with either operand: the
  result owns a copy of every container it carries, so adding to the result
  cannot rewrite an input, and mutating an input cannot rewrite a result. The
  aliasing reached array, bitmap and run containers alike
- Adding an id to a run container whose cardinality already exceeded the
  4096-value array range produced an *array* container above that range. The
  writer serializes by container shape while the reader picks the shape from
  the cardinality, so the output could not be read back (a 5001-id bitmap
  serialized to 10018 bytes that no parse accepted). `add` now chooses the shape
  from the cardinality it produces, and a whitebox invariant checker (arrays at
  most 4096, bitmaps above, runs strictly smaller and disjoint) runs after mixed
  add / union / intersect / `run_optimize` sequences

## [0.1.0] - 2026-10-19

### Added

- Repository scaffold: `moon.mod`, `README.md`, `CHANGELOG.md` and the public
  roadmap in `docs/ROADMAP.md`
- Apache-2.0 license
- Pre-commit hook (`.githooks/`) and a CI gate (`.github/workflows/ci.yml`)
- Acceptance rig, Python half (`harness/`): reference sample generator with
  reproducibility check (`make_refs.py`), Thrift-compact page extractor
  (`parquet_pages.py`, `extract_pages.py`), byte differ with first-divergence
  reporting (`diff_bytes.py`), pinned judge versions and the reference samples covering
  PLAIN, RLE_DICTIONARY, DELTA_BINARY_PACKED, BYTE_STREAM_SPLIT and RLE
- Minimal Parquet writer in MoonBit (`harness/writer_min/`): Thrift compact
  metadata, one V1 data page, `PAR1` container; writes a required int32 column
  that DuckDB and pyarrow both read back with equal values
- Dual-judge read-back (`harness/read_back.py`, `harness/duck_read.sh`) so the
  container layer is checked by both readers and, when given, the expected
  PLAIN bytes
- `primitives` package: ULEB128 and zigzag varints with offset-carrying decode
  errors, contiguous LSB-first bit packing and unpacking, bit width from a
  maximum value; whitebox byte-level tests plus quickcheck round-trip
  properties for every width from 0 to 64
- `primitives` is the first library package; `moonbitlang/quickcheck` is a
  test-only dependency
- `types` package: the neutral column model (`PhysicalType`, `Encoding`,
  `ColBuf`, `EncodingStats`) and `EncodingError` with byte offsets
- PLAIN encoding and decoding for all six physical types (`encoders/plain.mbt`),
  with little-endian fixed-width values, length-prefixed byte arrays and
  LSB-first bit-packed booleans
- `facade.mbt`: `encode_column` / `decode_column`, keyed by `ColBuf`, reporting
  value count and bytes appended; unimplemented families raise `Unsupported`
- The minimal Parquet writer gains a `--library` mode that wraps the body
  produced by `encode_column`, and both modes produce identical files that
  DuckDB and pyarrow read back

- RLE / bit-packed hybrid (`encoders/rle.mbt`) with the reference implementation's
  run-selection heuristic: eight-value buffering, repeated runs from eight
  values, literal runs capped at 63 groups, end-flush padding. Byte-identical
  to parquet-cpp on boolean streams and dictionary indices
- Boolean RLE values carry the spec's 4-byte length prefix; the facade wires
  `Encoding::Rle` for boolean columns and reports `TypeMismatch` elsewhere
- Harness: `make_rle_cases.py` + `check_rle.py` + `rle_probe/` diff the
  library's stream against the reference, and `writer_min --rle` proves the
  container path with both judges

- CI: the test matrix now covers native, wasm-gc and js; a harness job checks
  fixture reproducibility, the RLE byte diff and container interop end to end

- Dictionary encoding (`encoders/dictionary.mbt`): first-appearance dictionary
  order, the reference bit-width rule, a PLAIN dictionary page and the hybrid
  index stream behind a one-byte width; per-column threshold fallback to PLAIN
- Harness: `make_dict_cases.py` + `check_dict.py` + `dict_probe/` byte-diff the
  dictionary page and the index stream; `writer_min --dict` proves the two-page
  container path with both judges
- First scoreboard numbers: the int32 fixture encodes to 10.25% of PLAIN and
  the string fixture to 3.38%

- Delta family (`encoders/delta.mbt`): DELTA_BINARY_PACKED with the reference
  block sizes (INT32 128, INT64 256, four miniblocks each), frame-of-reference
  deltas and per-miniblock widths; DELTA_LENGTH_BYTE_ARRAY and
  DELTA_BYTE_ARRAY built on it
- Harness: `make_delta_cases.py` + `check_delta.py` + `delta_probe/` cover both
  integer widths and both string encodings; `writer_min --delta` proves the
  container path with both judges
- Scoreboard: delta-packed int64 0.33% of PLAIN, int32 26.98%, delta length
  67.25%, delta byte array 9.03% on the fixtures

- BYTE_STREAM_SPLIT (`encoders/byte_stream_split.mbt`) for float and double:
  one plane per byte position, byte-identical to the reference and read back by
  both judges through the container
- FSST-style string compression (`encoders/fsst.mbt`): deterministic symbol
  table built from the column, greedy longest match, escape literals. Parquet
  has no native FSST, so the criteria are round trip and the scoreboard
- Harness: `make_bss_cases.py` + `check_bss.py` + `bss_probe/` for the byte
  diff, `check_fsst.py` + `fsst_probe/` for round trip and ratio
- Scoreboard: BYTE_STREAM_SPLIT is size-neutral by design; FSST reaches 60.38%
  and 74.51% of PLAIN on the two string fixtures

- A runnable demo (`examples/encode_demo`): encodes one column with every
  applicable family, decodes it back and prints bytes against the PLAIN
  baseline; the README now carries the encoding table, fixture scoreboard,
  boundaries and seam table
- FSST stores raw values when compression does not pay (never larger than the
  raw size by more than a byte) and builds its symbol table from a bounded
  sample, so high-entropy and large inputs stay cheap
- A throughput bench (`harness/bench`, `harness/scoreboard.py`) and
  `docs/scoreboard.md`: on the reference machine native reaches 2.3 GB/s
  encoding and 3.2 GB/s decoding for monotonic INT64 deltas; wasm-gc 1.1 and
  1.0 GB/s
- First consumer integration, on moonlake's `main` (read side, write path,
  spill re-encoding); it stays out of this package, which keeps a stable
  version-numbered surface

P0 through P4 are complete, and this is the first published release.

[Unreleased]: https://github.com/superbigcup325/colenc/compare/v0.2.0...HEAD
[0.2.1]: https://github.com/superbigcup325/colenc/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/superbigcup325/colenc/compare/v0.1.4...v0.2.0
[0.1.4]: https://github.com/superbigcup325/colenc/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/superbigcup325/colenc/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/superbigcup325/colenc/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/superbigcup325/colenc/releases/tag/v0.1.1
[0.1.0]: https://github.com/superbigcup325/colenc/releases/tag/v0.1.0
