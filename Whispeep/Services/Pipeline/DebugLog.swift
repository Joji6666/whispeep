#if DEBUG
import Foundation

/// DEBUG 전용 파일 로그.
///
/// 왜 stderr로 부족한가: `devicectl device process launch --console`은 기기가 잠기면
/// 세션이 끊기고, 그 순간까지의 출력이 통째로 사라진다. 정작 봐야 하는 마지막 줄이
/// 그때 날아간다. 파일로 남기면 앱이 어떻게 죽든 `devicectl device copy from`으로
/// 꺼내 볼 수 있다.
///
/// 켜는 조건은 기존 디버그 훅과 같다(`-whispeep.debug-timing` 또는
/// `-whispeep.debug-speakers`). 프로세스당 한 번 파일을 비우고 시작하므로, 한 번의
/// 실행 기록만 담긴다.
enum DebugLog {
    static let isEnabled =
        ProcessInfo.processInfo.arguments.contains("-whispeep.debug-timing")
        || ProcessInfo.processInfo.arguments.contains("-whispeep.debug-speakers")

    /// `Documents/whispeep-debug.log`. 처음 쓰는 시점에 만들어지고, 그때 이전 내용을 지운다.
    private static let url: URL? = {
        guard isEnabled else { return nil }
        guard let directory = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        ).first else { return nil }
        let url = directory.appendingPathComponent("whispeep-debug.log")
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// 동기 쓰기. SIGKILL로 죽는 경우가 있어서 비동기로 미루면 정작 필요한 마지막
    /// 줄이 사라진다. 디버그 빌드에만 있고 줄 수가 적으므로 비용은 무시할 만하다.
    static func write(_ line: String) {
        guard isEnabled, let url else { return }
        let data = Data("\(stamp.string(from: Date())) \(line)\n".utf8)

        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? data.write(to: url, options: .atomic)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
#endif
