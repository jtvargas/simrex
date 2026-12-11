public enum ProgressScope {
    @TaskLocal public static var report: (@Sendable (String) -> Void)?
}
