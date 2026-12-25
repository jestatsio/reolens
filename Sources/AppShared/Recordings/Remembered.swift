/// Keeps the last result. A screen is built again for every key typed and every message,
/// and sorting a day's clips each time would make it slow.
@MainActor
final class Remembered<Input: Equatable, Output> {
    private var last: (input: Input, output: Output)?

    /// - Parameter input: Everything that `make` reads.
    func output(for input: Input, make: () -> Output) -> Output {
        if let last, last.input == input { return last.output }
        let output = make()
        last = (input, output)
        return output
    }
}
