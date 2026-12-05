import CXVFAudioRing
import Foundation

enum XVFContinuousClock {
    static func now() -> TimeInterval {
        xvf_host_time_to_seconds(xvf_monotonic_host_time())
    }
}
