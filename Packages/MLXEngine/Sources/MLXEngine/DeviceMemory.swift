import Foundation
#if os(iOS)
import os
#endif

public enum DeviceMemory {
    /// Bytes this process can still allocate before iOS terminates it. Reflects the
    /// increased-memory-limit entitlement when it's active. nil where the OS doesn't report it.
    public static func available() -> Int? {
        #if os(iOS) && !targetEnvironment(simulator)
        return Int(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    /// Rough peak need for a model: its weights plus room for the KV cache and working buffers.
    public static func estimatedNeed(weightsBytes: Int) -> Int {
        weightsBytes + weightsBytes / 4 + 400 * 1_048_576
    }
}
