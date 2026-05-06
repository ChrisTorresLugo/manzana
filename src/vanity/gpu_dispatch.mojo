# =============================================================================
# GPU Dispatch - Metal compute via FFI
# =============================================================================
# Loads libmetal_shim.dylib and calls into the Metal wrapper to generate
# seeds on the GPU. Falls back to CPU seed generation if unavailable.
# =============================================================================

from ffi import OwnedDLHandle, external_call


@fieldwise_init
struct GpuResult(Copyable):
    """Result from GPU seed generation."""
    var seed_buffer: List[UInt8]
    var num_seeds: UInt32


struct MetalGPU:
    """Wrapper for Metal GPU seed generation via the C-ABI shim."""
    var _handle: OwnedDLHandle
    var _ctx_addr: Int
    var _available: Bool
    var _threadgroup_size: UInt32
    var _device_name: String
    var _status: String

    fn __init__(out self, kernel_path: String) raises:
        """Try to initialize Metal GPU.

        Raises if the shim dylib cannot be loaded at all.
        If Metal is not supported on this device, _available will be False.
        """
        self._available = False
        self._threadgroup_size = UInt32(256)
        self._device_name = String("N/A")
        self._status = String("initializing")
        self._ctx_addr = 0

        try:
            self._handle = OwnedDLHandle("./libmetal_shim.dylib")
        except:
            self._status = String("failed to load ./libmetal_shim.dylib")
            try:
                # Fallback: load a dummy handle so the struct is fully initialized.
                # This handle is never used for Metal calls.
                self._handle = OwnedDLHandle("/usr/lib/libSystem.B.dylib")
            except:
                raise Error("Failed to initialize dynamic loader")
            return

        # Check if Metal is available on this device
        var is_avail_fn = self._handle.get_function[fn () -> Int32](
            "metal_is_available"
        )
        var availability_probe = is_avail_fn()
        if availability_probe == 0:
            self._status = String("metal_is_available returned false; trying metal_init")

        # Initialize Metal context.
        # Pass pointer as Int to avoid UnsafePointer parameterization issues.
        var kp = kernel_path
        var init_fn = self._handle.get_function[fn (Int) -> Int]("metal_init")
        self._ctx_addr = init_fn(Int(kp.as_c_string_slice().unsafe_ptr()))

        if self._ctx_addr == 0:
            if availability_probe == 0:
                self._status = String("metal_is_available returned false and metal_init returned null for kernel path: ") + kernel_path
            else:
                self._status = String("metal_init returned null for kernel path: ") + kernel_path
            return

        self._available = True
        self._status = String("available")

        # Get recommended threadgroup size
        var tg_fn = self._handle.get_function[fn (Int) -> UInt32](
            "metal_recommended_threadgroup_size"
        )
        self._threadgroup_size = tg_fn(self._ctx_addr)

        # Get device name (returned as raw C string address)
        var name_fn = self._handle.get_function[fn (Int) -> Int](
            "metal_device_name"
        )
        var name_addr = name_fn(self._ctx_addr)
        if name_addr != 0:
            var slen = external_call["strlen", Int](name_addr)
            if slen > 0:
                var name_buf = List[UInt8](capacity=slen + 1)
                for _ in range(slen + 1):
                    name_buf.append(0)
                _ = external_call["memcpy", Int](
                    Int(name_buf.unsafe_ptr()), name_addr, slen
                )
                var name_bytes = List[UInt8](capacity=slen + 1)
                for j in range(slen):
                    name_bytes.append(name_buf[j])
                name_bytes.append(0)
                self._device_name = String(unsafe_from_utf8=name_bytes^)

    fn is_available(self) -> Bool:
        return self._available

    fn device_name(self) -> String:
        return self._device_name

    fn status(self) -> String:
        return self._status

    fn threadgroup_size(self) -> UInt32:
        return self._threadgroup_size

    fn generate_seeds(
        self,
        master_key: UInt64,
        start_counter: UInt64,
        num_threads: UInt32,
        seeds_per_thread: UInt32,
        batch_size: UInt32,
    ) -> GpuResult:
        """Dispatch GPU seed generation.

        Returns GpuResult with flat seed buffer and count.
        """
        if not self._available:
            var empty = List[UInt8]()
            return GpuResult(empty^, UInt32(0))

        var max_seeds = batch_size
        var buffer_size = Int(max_seeds) * 32

        # Use Lists as backing buffers, get raw pointers
        var output_buf = List[UInt8](capacity=buffer_size)
        for _ in range(buffer_size):
            output_buf.append(UInt8(0))

        var key_lo = UInt32(master_key & UInt64(0xFFFFFFFF))
        var key_hi = UInt32(master_key >> UInt64(32))
        var ctr_lo = UInt32(start_counter & UInt64(0xFFFFFFFF))
        var ctr_hi = UInt32(start_counter >> UInt64(32))

        # Use explicit scalar params to avoid pointer marshalling issues.
        var gen_fn = self._handle.get_function[
            fn (
                Int, Int, Int, Int, Int, Int, Int, Int, Int, Int
            ) -> UInt32
        ]("metal_generate_seeds")

        var count = gen_fn(
            self._ctx_addr,
            Int(key_lo),
            Int(key_hi),
            Int(ctr_lo),
            Int(ctr_hi),
            Int(seeds_per_thread),
            Int(max_seeds),
            Int(output_buf.unsafe_ptr()),
            Int(num_threads),
            Int(self._threadgroup_size),
        )

        # Trim output to actual size
        var result = List[UInt8](capacity=Int(count) * 32)
        for i in range(Int(count) * 32):
            result.append(output_buf[i])

        return GpuResult(result^, count)

    fn vanity_grind(
        self,
        master_key: UInt64,
        start_counter: UInt64,
        prefix: String,
        num_threads: UInt32,
        max_matches: UInt32,
    ) -> GpuResult:
        """Dispatch full GPU vanity grind pipeline.

        The GPU does the complete pipeline: Philox -> SHA-512 -> clamp ->
        scalar_mult -> encode -> prefix_check. Only matching seeds come back.
        Returns GpuResult with flat seed buffer and count of matches.
        """
        if not self._available:
            var empty = List[UInt8]()
            return GpuResult(empty^, UInt32(0))

        var buffer_size = Int(max_matches) * 64  # 64 bytes per match (seed + pubkey)

        # Output buffer for matching seeds
        var output_buf = List[UInt8](capacity=buffer_size)
        for _ in range(buffer_size):
            output_buf.append(UInt8(0))

        # Keep one seed per thread for stability on current Apple GPU compiler.
        var seeds_per_thread = UInt32(1)
        var dispatch_threads = num_threads
        if dispatch_threads == UInt32(0):
            dispatch_threads = UInt32(1)

        var key_lo = UInt32(master_key & UInt64(0xFFFFFFFF))
        var key_hi = UInt32(master_key >> UInt64(32))
        var ctr_lo = UInt32(start_counter & UInt64(0xFFFFFFFF))
        var ctr_hi = UInt32(start_counter >> UInt64(32))

        # Prefix: use the String's internal buffer directly via C-string pointer
        var prefix_str = prefix  # Keep local copies alive
        var suffix_str = String("")
        var prefix_len = UInt32(len(prefix_str))
        var suffix_len = UInt32(len(suffix_str))
        var prefix_cptr = Int(prefix_str.as_c_string_slice().unsafe_ptr())
        var suffix_cptr = Int(suffix_str.as_c_string_slice().unsafe_ptr())

        # Get grind function
        var grind_fn = self._handle.get_function[
            fn (
                Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int
            ) -> UInt32
        ]("metal_vanity_grind")

        # Use smaller threadgroup for grind kernel (register pressure)
        var tg = self._threadgroup_size
        if tg > UInt32(64):
            tg = UInt32(64)

        var count = grind_fn(
            self._ctx_addr,
            Int(key_lo),
            Int(key_hi),
            Int(ctr_lo),
            Int(ctr_hi),
            Int(seeds_per_thread),
            Int(max_matches),
            prefix_cptr,
            Int(prefix_len),
            suffix_cptr,
            Int(suffix_len),
            Int(output_buf.unsafe_ptr()),
            Int(dispatch_threads),
            Int(tg),
        )

        # Trim output to actual size (64 bytes per match)
        var result = List[UInt8](capacity=Int(count) * 64)
        for i in range(Int(count) * 64):
            result.append(output_buf[i])

        return GpuResult(result^, count)

    fn vanity_grind_async(
        self,
        master_key: UInt64,
        start_counter: UInt64,
        prefix: String,
        num_threads: UInt32,
        max_matches: UInt32,
    ) -> Int:
        """Dispatch async GPU vanity grind. Returns a flight handle (as Int).

        Call vanity_grind_wait() to collect results after CPU work.
        """
        if not self._available:
            return 0

        # Keep one seed per thread for stability on current Apple GPU compiler.
        var seeds_per_thread = UInt32(1)
        var dispatch_threads = num_threads
        if dispatch_threads == UInt32(0):
            dispatch_threads = UInt32(1)

        var key_lo = UInt32(master_key & UInt64(0xFFFFFFFF))
        var key_hi = UInt32(master_key >> UInt64(32))
        var ctr_lo = UInt32(start_counter & UInt64(0xFFFFFFFF))
        var ctr_hi = UInt32(start_counter >> UInt64(32))

        var prefix_str = prefix
        var suffix_str = String("")
        var prefix_len = UInt32(len(prefix_str))
        var suffix_len = UInt32(len(suffix_str))
        var prefix_cptr = Int(prefix_str.as_c_string_slice().unsafe_ptr())
        var suffix_cptr = Int(suffix_str.as_c_string_slice().unsafe_ptr())

        var async_fn = self._handle.get_function[
            fn (
                Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int
            ) -> Int
        ]("metal_vanity_grind_async")

        var tg = self._threadgroup_size
        if tg > UInt32(64):
            tg = UInt32(64)

        var flight = async_fn(
            self._ctx_addr,
            Int(key_lo),
            Int(key_hi),
            Int(ctr_lo),
            Int(ctr_hi),
            Int(seeds_per_thread),
            Int(max_matches),
            prefix_cptr,
            Int(prefix_len),
            suffix_cptr,
            Int(suffix_len),
            Int(dispatch_threads),
            Int(tg),
        )
        return flight

    fn vanity_grind_match(
        self,
        master_key: UInt64,
        start_counter: UInt64,
        prefix: String,
        suffix: String,
        num_threads: UInt32,
        max_matches: UInt32,
    ) -> GpuResult:
        if not self._available:
            var empty = List[UInt8]()
            return GpuResult(empty^, UInt32(0))

        var buffer_size = Int(max_matches) * 64
        var output_buf = List[UInt8](capacity=buffer_size)
        for _ in range(buffer_size):
            output_buf.append(UInt8(0))

        var key_lo = UInt32(master_key & UInt64(0xFFFFFFFF))
        var key_hi = UInt32(master_key >> UInt64(32))
        var ctr_lo = UInt32(start_counter & UInt64(0xFFFFFFFF))
        var ctr_hi = UInt32(start_counter >> UInt64(32))

        var prefix_str = prefix
        var suffix_str = suffix
        var prefix_len = UInt32(len(prefix_str))
        var suffix_len = UInt32(len(suffix_str))
        var prefix_cptr = Int(prefix_str.as_c_string_slice().unsafe_ptr())
        var suffix_cptr = Int(suffix_str.as_c_string_slice().unsafe_ptr())

        var grind_fn = self._handle.get_function[
            fn (
                Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int
            ) -> UInt32
        ]("metal_vanity_grind")

        var tg = self._threadgroup_size
        if tg > UInt32(64):
            tg = UInt32(64)

        var dispatch_threads = num_threads
        if dispatch_threads == UInt32(0):
            dispatch_threads = UInt32(1)

        var count = grind_fn(
            self._ctx_addr,
            Int(key_lo),
            Int(key_hi),
            Int(ctr_lo),
            Int(ctr_hi),
            Int(1),
            Int(max_matches),
            prefix_cptr,
            Int(prefix_len),
            suffix_cptr,
            Int(suffix_len),
            Int(output_buf.unsafe_ptr()),
            Int(dispatch_threads),
            Int(tg),
        )

        var result = List[UInt8](capacity=Int(count) * 64)
        for i in range(Int(count) * 64):
            result.append(output_buf[i])

        return GpuResult(result^, count)

    fn vanity_grind_wait(
        self,
        flight: Int,
        max_matches: UInt32,
    ) -> GpuResult:
        """Wait for async vanity grind to complete. Returns matches."""
        if flight == 0:
            var empty = List[UInt8]()
            return GpuResult(empty^, UInt32(0))

        var buffer_size = Int(max_matches) * 64
        var output_buf = List[UInt8](capacity=buffer_size)
        for _ in range(buffer_size):
            output_buf.append(UInt8(0))

        var wait_fn = self._handle.get_function[
            fn (Int, Int, UInt32) -> UInt32
        ]("metal_vanity_grind_wait")

        var count = wait_fn(
            flight,
            Int(output_buf.unsafe_ptr()),
            max_matches,
        )

        var result = List[UInt8](capacity=Int(count) * 64)
        for i in range(Int(count) * 64):
            result.append(output_buf[i])

        return GpuResult(result^, count)

    fn destroy(self):
        """Release Metal resources."""
        if self._available:
            var destroy_fn = self._handle.get_function[
                fn (Int) -> NoneType
            ]("metal_destroy")
            destroy_fn(self._ctx_addr)
