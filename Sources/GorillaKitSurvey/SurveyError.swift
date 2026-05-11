import Foundation

// Internal error type for the SDK's HTTP machinery. Never thrown out
// of the public SurveyClient surface — every failure resolves to a
// nil return / dropped submission and an os.Logger entry.
internal enum SurveyError: Error {
    case network(URLError)
    case httpStatus(code: Int, problemCode: String?)
    case decode(Error)
    case cancelled
}

// Decoded body of an `application/problem+json` response. Only `code`
// is read by the retry/disambiguation logic; the rest is ignored.
internal struct ProblemDocument: Decodable {
    let code: String?
    let message: String?
}
