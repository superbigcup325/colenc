/// Whitebox tests for the Roaring bitmap: the portable layout byte for byte
/// against the reference's own output, the container choice bits, the set
/// operations and the malformed inputs.

///|
test "roaring: empty bitmap is the bare no-run header" {
  let bitmap = RoaringBitmap::new()
  // cookie 12346 (u32) then size 0
  assert_eq(bitmap.to_bytes(), b"\x3a\x30\x00\x00\x00\x00\x00\x00")
}

///|
test "roaring: one id serializes as an array container with an offset" {
  let bitmap = RoaringBitmap::from_ids([0]) catch { _ => RoaringBitmap::new() }
  // cookie, size 1, key 0, card-1 0, offset 16, value 0
  assert_eq(
    bitmap.to_bytes(),
    b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x10\x00\x00\x00\x00\x00",
  )
}

///|
test "roaring: three consecutive ids keep the array form" {
  let bitmap = RoaringBitmap::from_ids([1, 2, 3]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(
    bitmap.to_bytes(),
    b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x02\x00\x10\x00\x00\x00\x01\x00\x02\x00\x03\x00",
  )
}

///|
test "roaring: the top of a container stays in the same key" {
  let bitmap = RoaringBitmap::from_ids([65535]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(
    bitmap.to_bytes(),
    b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x10\x00\x00\x00\xff\xff",
  )
}

///|
test "roaring: two containers get one offset each" {
  let bitmap = RoaringBitmap::from_ids([0, 65536]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(
    bitmap.to_bytes(),
    b"\x3a\x30\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x18\x00\x00\x00\x1a\x00\x00\x00\x00\x00\x00\x00",
  )
}

///|
test "roaring: appended serialization keeps offsets relative to its start" {
  let bitmap = RoaringBitmap::from_ids([0, 65536]) catch {
    _ => abort("from_ids raised")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(b"prefix")
  bitmap.serialize(out)
  let expected = @buffer.Buffer()
  expected.write_bytesview(b"prefix")
  expected.write_bytesview(bitmap.to_bytes())
  assert_eq(out.to_bytes(), expected.to_bytes())
  let back = RoaringBitmap::from_bytes(out.to_bytes()[6:]) catch {
    error =>
      fail(
        "appended bitmap did not decode: \{@types.EncodingError::message(error)}",
      )
  }
  assert_eq(back.to_array(), [0, 65536])
}

///|
test "roaring: four containers still carry the offset table" {
  let bitmap = RoaringBitmap::from_ids([0, 65536, 131072, 196608]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(
    bitmap.to_bytes(),
    b"\x3a\x30\x00\x00\x04\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\x00\x03\x00\x00\x00\x28\x00\x00\x00\x2a\x00\x00\x00\x2c\x00\x00\x00\x2e\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00",
  )
}

///|
test "roaring: run optimisation switches the cookie and drops the offsets" {
  let values : Array[Int32] = []
  for value in 0..<100 {
    values.push(value)
  }
  for value in 200..<300 {
    values.push(value)
  }
  let bitmap = RoaringBitmap::from_ids(values) catch {
    _ => RoaringBitmap::new()
  }
  bitmap.run_optimize()
  // run cookie | (size-1) << 16, run bitmap 0x01, key 0, card-1 199, two runs
  assert_eq(
    bitmap.to_bytes(),
    b"\x3b\x30\x00\x00\x01\x00\x00\xc7\x00\x02\x00\x00\x00\x63\x00\xc8\x00\x63\x00",
  )
}

///|
test "roaring: a tie in run size keeps the array form" {
  // card 5, two runs: array is 10 bytes, run form is 10 bytes, so no switch
  let bitmap = RoaringBitmap::from_ids([0, 1, 2, 100, 101]) catch {
    _ => RoaringBitmap::new()
  }
  bitmap.run_optimize()
  let cookie = bitmap.to_bytes()[0].to_int() |
    (bitmap.to_bytes()[1].to_int() << 8)
  assert_eq(cookie, 12346)
}

///|
test "roaring: array containers hold 4096 ids and bitmaps take the 4097th" {
  let boundary : Array[Int32] = []
  for value in 0..<4096 {
    boundary.push(value)
  }
  let exact = RoaringBitmap::from_ids(boundary) catch {
    _ => RoaringBitmap::new()
  }
  let beyond : Array[Int32] = boundary.copy()
  beyond.push(4096)
  let overflow = RoaringBitmap::from_ids(beyond) catch {
    _ => RoaringBitmap::new()
  }
  // both payloads are 8192 bytes, so the container shape is what differs
  assert_eq(exact.cardinality(), 4096)
  assert_eq(overflow.cardinality(), 4097)
  assert_eq(exact.to_bytes().length(), 8208)
  assert_eq(overflow.to_bytes().length(), 8208)
  match exact.containers[0] {
    ArrayContainer(values) => assert_eq(values.length(), 4096)
    _ => fail("4096 ids must stay an array container")
  }
  match overflow.containers[0] {
    BitmapContainer(words) => assert_eq(words.length(), 1024)
    _ => fail("4097 ids must become a bitmap container")
  }
}

///|
test "roaring: round trip keeps the ids and their order" {
  let ids : Array[Int32] = [5, 0, 70000, 65535, 65536, 2147483647]
  let bitmap = RoaringBitmap::from_ids(ids) catch { _ => RoaringBitmap::new() }
  let bytes = bitmap.to_bytes()
  let back = RoaringBitmap::from_bytes(bytes) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(back.to_array(), [0, 5, 65535, 65536, 70000, 2147483647])
  assert_eq(back.cardinality(), 6)
  assert_true(back.contains(70000))
  assert_false(back.contains(70001))
}

///|
test "roaring: union and intersect agree with set arithmetic" {
  let left = RoaringBitmap::from_ids([1, 2, 3, 100000]) catch {
    _ => RoaringBitmap::new()
  }
  let right = RoaringBitmap::from_ids([3, 4, 100000, 200000]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(left.union(right).to_array(), [1, 2, 3, 4, 100000, 200000])
  assert_eq(left.intersect(right).to_array(), [3, 100000])
  assert_eq(left.intersect(right).cardinality(), 2)
  let disjoint = RoaringBitmap::from_ids([9]) catch {
    _ => RoaringBitmap::new()
  }
  assert_eq(left.intersect(disjoint).cardinality(), 0)
}

///|
test "roaring: negative ids and the u32 half are refused" {
  let negative : Array[Int32] = [-1]
  try RoaringBitmap::from_ids(negative) catch {
    @types.EncodingError::OutOfRange(value, offset) => {
      assert_eq(value, -1L)
      assert_eq(offset, 0)
    }
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("a negative id must be refused")
  }
}

///|
test "roaring: decoding refuses ids above the int32 range" {
  // key 0x8000, low 0: the portable u32 id 0x80000000 is not an INT32 id.
  let bytes = b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x80\x00\x00\x10\x00\x00\x00\x00\x00"
  try RoaringBitmap::from_bytes(bytes) catch {
    @types.EncodingError::OutOfRange(value, offset) => {
      assert_eq(value, 2147483648L)
      assert_eq(offset, 8)
    }
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("an id above INT32 max must be refused")
  }
}

///|
test "roaring: a portable run cookie can describe only array containers" {
  // One key, no run flags, no offsets, and a one-element array body.
  let frame = b"\x3b\x30\x00\x00\x00\x00\x00\x00\x00\x2a\x00"
  let (bitmap, consumed) = RoaringBitmap::from_bytes_with_consumed(frame)
  assert_eq(bitmap.to_array(), [42])
  assert_eq(consumed, 11)
}

///|
test "roaring: truncated and malformed inputs raise with an offset" {
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(b"\x3a\x30\x01\x00\x00\x00\x00\x00"))
  })
  match error {
    @types.EncodingError::Corrupt(0) => ()
    _ => fail("the entire no-run cookie must match")
  }
  try RoaringBitmap::from_bytes(b"\x3a\x30\x00\x00") catch {
    @types.EncodingError::Truncated(offset, need, available) => {
      assert_eq(offset, 4)
      assert_eq(need, 4)
      assert_eq(available, 0)
    }
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("a four-byte stream must be refused")
  }
  try RoaringBitmap::from_bytes(b"\xff\x00\x00\x00\x00\x00\x00\x00") catch {
    @types.EncodingError::InvalidTag(tag) => assert_eq(tag, 255)
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("an unknown cookie must be refused")
  }
}

///|
/// The serializer derives each container's card and body size in one match
/// instead of calling the helpers; this pins the two views together, on every
/// shape, so a divergence cannot hide in a path the byte diff does not reach.
fn check_serialization_plan(bitmap : RoaringBitmap) -> Unit raise {
  let (cards, sizes, flags, with_runs, total) = bitmap.roaring_serialized_plan()
  let size = bitmap.keys.length()
  assert_eq(cards.length(), size)
  assert_eq(sizes.length(), size)
  let mut expected_runs = false
  for index in 0..<size {
    assert_eq(cards[index], container_cardinality(bitmap.containers[index]))
    assert_eq(sizes[index], container_byte_size(bitmap.containers[index]))
    let flag = (flags[index / 8] >> (index % 8)) & 1
    match bitmap.containers[index] {
      RunContainer(_) => {
        expected_runs = true
        assert_eq(flag, 1)
      }
      _ => assert_eq(flag, 0)
    }
  }
  assert_eq(with_runs, expected_runs)
  assert_eq(total, bitmap.to_bytes().length())
}

///|
test "roaring: the serialization plan agrees with the per-container helpers" {
  // array containers
  let sparse : Array[Int32] = Array::makei(3200, fn(i) { i * 2048 })
  let array = RoaringBitmap::from_ids(sparse) catch { _ => abort("raise") }
  check_serialization_plan(array)
  // one bitmap container
  let dense : Array[Int32] = Array::makei(5000, fn(i) { i })
  let bitmap = RoaringBitmap::from_ids(dense) catch { _ => abort("raise") }
  check_serialization_plan(bitmap)
  // run containers after optimisation
  let contiguous : Array[Int32] = Array::makei(8000, fn(i) { i * 2 })
  let runs = RoaringBitmap::from_ids(contiguous) catch { _ => abort("raise") }
  runs.run_optimize()
  check_serialization_plan(runs)
  // all three shapes at once
  let mixed : Array[Int32] = []
  for id in [1, 5, 9, 13] {
    mixed.push(id)
  }
  for index in 0..<5000 {
    mixed.push(65536 + index * 2)
  }
  for index in 0..<8000 {
    mixed.push(196608 + index)
  }
  let all = RoaringBitmap::from_ids(mixed) catch { _ => abort("raise") }
  check_serialization_plan(all)
  all.run_optimize()
  check_serialization_plan(all)
  // and the empty bitmap
  check_serialization_plan(RoaringBitmap::new())
}

///|
test "roaring: a truncated table or body reports where it ran out" {
  // The reader validates a range and then walks it with a cursor, so the
  // offsets these errors carry are part of the contract too.
  let cases : Array[(Bytes, Int32, Int32, Int32)] = [
    (b"\x3a\x30\x00\x00\x02\x00\x00\x00", 8, 8, 0),
    (b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00", 12, 4, 0),
    (
      b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x01\x00\x10\x00\x00\x00\x05\x00",
      16, 4, 2,
    ),
    (b"\x3b\x30\x00\x00\x01\x00\x00\x05\x00\x02\x00\x00\x00\x03\x00", 11, 8, 4),
  ]
  for case in cases {
    let (bytes, want_offset, want_need, want_available) = case
    try RoaringBitmap::from_bytes(bytes) catch {
      @types.EncodingError::Truncated(offset, need, available) => {
        assert_eq(offset, want_offset)
        assert_eq(need, want_need)
        assert_eq(available, want_available)
      }
      other => fail("unexpected error \{@types.EncodingError::message(other)}")
    } noraise {
      _ => fail("a truncated stream must be refused")
    }
  }
}

///|
test "roaring: values that do not ascend inside a container are refused" {
  // card 2, body [5, 3]: the second value is the one that breaks the order
  let bytes = b"\x3a\x30\x00\x00\x01\x00\x00\x00\x00\x00\x01\x00\x10\x00\x00\x00\x05\x00\x03\x00"
  try RoaringBitmap::from_bytes(bytes) catch {
    @types.EncodingError::Corrupt(offset) => assert_eq(offset, 18)
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("descending values must be refused")
  }
}

///|
test "roaring: decoding refuses a run that crosses its container boundary" {
  // One run [65535, 65536] in key 0: its second value belongs to key 1.
  let bytes = b"\x3b\x30\x00\x00\x01\x00\x00\x01\x00\x01\x00\xff\xff\x01\x00"
  try RoaringBitmap::from_bytes(bytes) catch {
    @types.EncodingError::Corrupt(offset) => assert_eq(offset, 11)
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("a run crossing the container boundary must be refused")
  }
}

///|
test "roaring: decoding refuses overlapping or out-of-order runs" {
  let cases : Array[(Bytes, Int32)] = [
    // [10, 14] followed by [14, 14] overlaps at 14.
    (
      b"\x3b\x30\x00\x00\x01\x00\x00\x05\x00\x02\x00\x0a\x00\x04\x00\x0e\x00\x00\x00",
      15,
    ),
    // [20, 20] followed by [10, 10] moves backwards.
    (
      b"\x3b\x30\x00\x00\x01\x00\x00\x01\x00\x02\x00\x14\x00\x00\x00\x0a\x00\x00\x00",
      15,
    ),
  ]
  for case in cases {
    let (bytes, want_offset) = case
    try RoaringBitmap::from_bytes(bytes) catch {
      @types.EncodingError::Corrupt(offset) => assert_eq(offset, want_offset)
      other => fail("unexpected error \{@types.EncodingError::message(other)}")
    } noraise {
      _ => fail("overlapping or out-of-order runs must be refused")
    }
  }
}

///|
test "roaring: a wrong offset in the table is detected" {
  // a valid two-container bitmap with the second offset moved by one
  let bytes = b"\x3a\x30\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x18\x00\x00\x00\x1b\x00\x00\x00\x00\x00\x00\x00"
  try RoaringBitmap::from_bytes(bytes) catch {
    @types.EncodingError::Corrupt(offset) => assert_eq(offset, 26)
    other => fail("unexpected error \{@types.EncodingError::message(other)}")
  } noraise {
    _ => fail("a wrong offset must be refused")
  }
}

// --- Regressions for operand aliasing and container-shape legality -------------
//
// The byte layout is a function of the container's shape: the writer emits an
// array body or a bitmap body from the container it holds, while the reader
// picks the shape from the cardinality. Two defects hid behind that coupling —
// a set operation that reused an operand's container by reference (so a later
// `add` rewrote the operand), and a run container that was de-optimised into an
// array above the 4096-value range (so the writer and reader disagreed about
// the body). Both are shape-invariant violations, which is why the cases below
// assert the invariants after every operation rather than the symptom alone.

///|
/// Build a bitmap or fail where the raise happened. The older cases in this file
/// turn a raise into an empty bitmap, which would hide a regression behind a
/// confusing assertion.
fn wb_bitmap(ids : Array[Int32]) -> RoaringBitmap raise {
  RoaringBitmap::from_ids(ids) catch {
    error => fail("from_ids raised: \{@types.EncodingError::message(error)}")
  }
}

///|
fn wb_parse(bytes : Bytes) -> RoaringBitmap raise {
  RoaringBitmap::from_bytes(bytes) catch {
    error => fail("from_bytes raised: \{@types.EncodingError::message(error)}")
  }
}

///|
fn consecutive_ids(start : Int32, count : Int32) -> Array[Int32] {
  Array::makei(count, fn(index) { start + index })
}

///|
/// Assert the container invariants the serialization depends on.
fn check_container_invariants(bitmap : RoaringBitmap) -> Unit raise {
  assert_eq(bitmap.keys.length(), bitmap.containers.length())
  for index in 0..<bitmap.keys.length() {
    if index > 0 {
      assert_true(
        bitmap.keys[index - 1] < bitmap.keys[index],
        msg="keys are strictly ascending",
      )
    }
    let container = bitmap.containers[index]
    let cardinality = container_cardinality(container)
    assert_true(cardinality > 0, msg="containers are never empty")
    match container {
      ArrayContainer(values) => {
        assert_true(
          cardinality <= ROARING_ARRAY_MAX,
          msg="an array container holds at most 4096 values",
        )
        assert_eq(values.length(), cardinality)
        for position in 0..<values.length() {
          assert_true(
            values[position] >= 0 && values[position] < ROARING_CONTAINER_VALUES,
            msg="an array value stays in the low half",
          )
          if position > 0 {
            assert_true(
              values[position - 1] < values[position],
              msg="array values are strictly ascending",
            )
          }
        }
      }
      BitmapContainer(words) => {
        assert_true(
          cardinality > ROARING_ARRAY_MAX,
          msg="a bitmap container holds more than 4096 values",
        )
        assert_eq(words.length(), ROARING_WORDS)
      }
      RunContainer(runs) => {
        assert_true(
          runs.length() % 2 == 0,
          msg="runs come as (start, length) pairs",
        )
        let mut covered = 0
        let mut position = 0
        while position < runs.length() {
          let start = runs[position]
          let length = runs[position + 1]
          assert_true(length >= 0, msg="a run length is non-negative")
          assert_true(
            start >= 0 && start + length < ROARING_CONTAINER_VALUES,
            msg="a run stays in the low half",
          )
          if position > 0 {
            let previous_end = runs[position - 2] + runs[position - 1]
            assert_true(
              start > previous_end + 1,
              msg="runs are disjoint and not adjacent",
            )
          }
          covered += length + 1
          position += 2
        }
        assert_eq(covered, cardinality)
        // `run_optimize` only adopts the run form when it is strictly smaller.
        let alternative = if cardinality <= ROARING_ARRAY_MAX {
          2 * cardinality
        } else {
          8 * ROARING_WORDS
        }
        assert_true(
          2 + 2 * runs.length() < alternative,
          msg="the run form is strictly smaller than the form it replaced",
        )
      }
    }
  }
}

///|
test "roaring: a union result is independent of its operands" {
  // Disjoint keys, one container per side: the result reuses a side as-is.
  let left = wb_bitmap([1, 2])
  let right = wb_bitmap([65536])
  let merged = left.union(right)
  merged.add(3)
  assert_eq(left.to_array(), [1, 2])
  assert_eq(right.to_array(), [65536])
  assert_eq(merged.to_array(), [1, 2, 3, 65536])
  // The same with bitmap containers.
  let dense_left = wb_bitmap(consecutive_ids(0, 5000))
  let dense_right = wb_bitmap(consecutive_ids(65536, 5000))
  let dense_merged = dense_left.union(dense_right)
  dense_merged.add(6000)
  assert_eq(dense_left.cardinality(), 5000)
  assert_eq(dense_left.contains(6000), false)
  assert_eq(dense_merged.cardinality(), 10001)
  // And with a run container on one side.
  let run_left = wb_bitmap(consecutive_ids(0, 5000))
  run_left.run_optimize()
  let run_merged = run_left.union(wb_bitmap([65536]))
  run_merged.add(6000)
  assert_eq(run_left.cardinality(), 5000)
  assert_eq(run_left.contains(6000), false)
  // Mutating an operand after the union leaves the result alone.
  let first = wb_bitmap([10, 20])
  let second = wb_bitmap([65536, 131072])
  let both = first.union(second)
  first.add(30)
  second.add(65537)
  assert_eq(both.to_array(), [10, 20, 65536, 131072])
  check_container_invariants(both)
  // Intersect keeps its operands too.
  let base = wb_bitmap(consecutive_ids(0, 100))
  let overlap = wb_bitmap(consecutive_ids(50, 100))
  let shared = base.intersect(overlap)
  shared.add(200)
  assert_eq(base.cardinality(), 100)
  assert_eq(base.contains(200), false)
  check_container_invariants(shared)
}

///|
test "roaring: adding after run_optimize keeps a legal container at every size" {
  for size in [4095, 4096, 4097, 5000, 65535] {
    let bitmap = wb_bitmap(consecutive_ids(0, size))
    bitmap.run_optimize()
    check_container_invariants(bitmap)
    bitmap.add(size)
    check_container_invariants(bitmap)
    assert_eq(bitmap.cardinality(), size + 1)
    assert_eq(bitmap.contains(size), true)
    let back = wb_parse(bitmap.to_bytes())
    check_container_invariants(back)
    assert_eq(back.to_array(), bitmap.to_array())
  }
}

///|
test "roaring: a run container that outgrows the array range becomes a bitmap" {
  let bitmap = wb_bitmap(consecutive_ids(0, 5000))
  bitmap.run_optimize()
  bitmap.add(6000)
  // Header of 16 bytes (cookie, container count, key/cardinality, offset) plus
  // one bitmap body; the array body of 5001 values would be 10002 bytes.
  assert_eq(bitmap.to_bytes().length(), 16 + 8 * ROARING_WORDS)
  let back = wb_parse(bitmap.to_bytes())
  assert_eq(back.cardinality(), 5001)
  assert_eq(back.contains(6000), true)
  assert_eq(back.to_array(), bitmap.to_array())
  check_container_invariants(back)
  // A value in a later key must not disturb the de-optimised container.
  let crossing = wb_bitmap(consecutive_ids(0, 5000))
  crossing.run_optimize()
  crossing.add(131072)
  check_container_invariants(crossing)
  assert_eq(crossing.cardinality(), 5001)
  assert_eq(wb_parse(crossing.to_bytes()).to_array(), crossing.to_array())
}

///|
test "roaring: adding a duplicate after run_optimize changes nothing" {
  let bitmap = wb_bitmap(consecutive_ids(0, 5000))
  bitmap.run_optimize()
  let before = bitmap.to_bytes()
  bitmap.add(4999)
  assert_eq(bitmap.to_bytes(), before)
  check_container_invariants(bitmap)
}

///|
test "roaring: mixed operation sequences keep the container invariants" {
  let mut bitmap = wb_bitmap([1, 2, 3, 65535, 65536])
  let mut state = 12345
  for step in 0..<48 {
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF
    let id = (state >> 9) & 0x1FFFF
    match step % 4 {
      0 => bitmap.add(id)
      1 => bitmap = bitmap.union(wb_bitmap(consecutive_ids(id, 40)))
      2 => bitmap = bitmap.intersect(wb_bitmap(consecutive_ids(id, 40)))
      _ => bitmap.run_optimize()
    }
    check_container_invariants(bitmap)
    let back = wb_parse(bitmap.to_bytes())
    assert_eq(back.to_array(), bitmap.to_array())
  }
}

///|
test "roaring: a sorted input builds the same containers as repeated adds" {
  // The bulk path is an optimisation, not a second definition: whatever the
  // shape rule settles on for repeated adds, the one-walk build must produce.
  let cases : Array[Array[Int32]] = [
    [],
    [0],
    [2147483647],
    [1, 1, 2, 2, 2, 3],
    consecutive_ids(0, 4096),
    consecutive_ids(0, 4097),
    consecutive_ids(0, 65536),
    consecutive_ids(65530, 20),
    [0, 65535, 65536, 131072, 2147483647],
    // The build reserves its capacity from the key span between the first and
    // the last id, so the cases that could break it are the ones where that
    // span says little: a gap wider than the container count, and the top key.
    [0, 131072],
    [0, 1, 2000000000],
    [2147483647 - 65536, 2147483647],
    Array::makei(5000, fn(i) { i * 13 }),
    Array::makei(4096, fn(i) { 70000 + i * 2 }),
  ]
  for ids in cases {
    let bulk = RoaringBitmap::from_ids(ids)
    let incremental = RoaringBitmap::new()
    for id in ids {
      incremental.add(id)
    }
    assert_eq(bulk.to_array(), incremental.to_array())
    assert_eq(bulk.to_bytes(), incremental.to_bytes())
    check_container_invariants(bulk)
    // Duplicates must not change anything, and the run form must agree too.
    let doubled : Array[Int32] = []
    for id in ids {
      doubled.push(id)
      doubled.push(id)
    }
    assert_eq(RoaringBitmap::from_ids(doubled).to_bytes(), bulk.to_bytes())
    bulk.run_optimize()
    incremental.run_optimize()
    assert_eq(bulk.to_bytes(), incremental.to_bytes())
  }
}

///|
test "roaring: an unsorted input still inserts one id at a time" {
  let ids : Array[Int32] = [9, 1, 7, 3, 3, 1, 65540, 65536, 0]
  let bitmap = RoaringBitmap::from_ids(ids)
  let incremental = RoaringBitmap::new()
  for id in ids {
    incremental.add(id)
  }
  assert_eq(bitmap.to_bytes(), incremental.to_bytes())
  check_container_invariants(bitmap)
}

///|
test "roaring: a declared container count the input cannot hold is refused" {
  // The flag table was sized from the declared count before any length check,
  // so an eight-byte stream could ask for 2^31 containers.
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(b"\x3a\x30\x00\x00\xff\xff\xff\x7f"))
  })
  match error {
    @types.EncodingError::Truncated(8, 2147483647, 0) => ()
    _ => abort("expected Truncated(8, 2147483647, 0)")
  }
  // and `4 * size` wrapped for 2^29, which passed the table check
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(b"\x3a\x30\x00\x00\x00\x00\x00\x20"))
  })
  match error {
    @types.EncodingError::Truncated(8, 2147483647, 0) => ()
    _ => abort("expected Truncated(8, 2147483647, 0)")
  }
}

///|
test "roaring: a run cookie with the top bit set is refused, not a panic" {
  // The upper half of the cookie is an unsigned u16 container count. Read with
  // an arithmetic shift it came out negative and `Array::make` panicked before
  // any length check could reject it.
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(b"\x3b\x30\x00\x80"))
  })
  match error {
    @types.EncodingError::Truncated(4, 131076, 0) => ()
    _ => abort("expected Truncated(4, 131076, 0)")
  }
}

///|
test "roaring: a declared cardinality above the ceiling is refused before it expands" {
  // A legal run pair describes 65,536 ids in six bytes, so the id count is not
  // bounded by the input the way PLAIN's is: a 29 KB frame reached 134M ids and
  // sized a 1 GiB id array, because the reader took the container table at its
  // word and nothing compared it with a ceiling.
  let full_container = b"\x3b\x30\x00\x00\x01\x00\x00\xff\xff\x01\x00\x00\x00\xff\xff"
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(full_container, max_values=65_535))
  })
  match error {
    @types.EncodingError::TooManyValues(count, limit) => {
      assert_eq(count, 65_536)
      assert_eq(limit, 65_535)
    }
    _ => abort("expected TooManyValues(65536, 65535)")
  }
  // At exactly the ceiling the same frame reads, and the wide accessor agrees
  // with the narrow one below the boundary.
  let bitmap = RoaringBitmap::from_bytes(full_container, max_values=65_536) catch {
    error => abort(@types.EncodingError::message(error))
  }
  assert_eq(bitmap.cardinality(), 65_536)
  assert_eq(bitmap.cardinality_wide(), 65_536L)
  assert_eq(bitmap.to_array().length(), 65_536)
}

///|
test "roaring: a full-domain bitmap round trips with a wide ceiling" {
  // One run covers every low value for each of the 32768 supported high keys.
  // This makes a full-domain fixture without materializing any expanded ids.
  let full : RoaringBitmap = {
    keys: Array::makei(32_768, index => index),
    containers: Array::make(32_768, RunContainer([0, 65_535])),
  }
  let bytes = full.to_bytes()
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(bytes, max_values=2_147_483_647L))
  })
  match error {
    @types.EncodingError::OutOfRange(2_147_483_648L, _) => ()
    _ => abort("expected the full-domain cardinality in the error")
  }
  let (back, consumed) = RoaringBitmap::from_bytes_with_consumed(
    bytes.exact_view(),
    max_values=2_147_483_648L,
  )
  assert_eq(back.cardinality_wide(), 2_147_483_648L)
  assert_eq(consumed, bytes.length())
  assert_true(back.contains(0))
  assert_true(back.contains(2_147_483_647))
}

///|
test "roaring: a negative ceiling is rejected before reading the bitmap" {
  let error = capture_error(() => {
    ignore(RoaringBitmap::from_bytes(b"", max_values=-1L))
  })
  match error {
    @types.EncodingError::InvalidArgument(_) => ()
    _ => abort("expected InvalidArgument for a negative max_values")
  }
}
