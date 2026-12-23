import Foundation

/// Error reasons in words, for alerts and messages in the window.
enum ErrorText {
    /// The reason without the file path, which the title of the message already names.
    static func reason(_ error: Error) -> String {
        switch error {
        case ParseError.parse(_, let line, let reason):
            return sentence(line > 0 ? "Line \(line): \(reason)" : reason)
        case ParseError.io(_, let reason):
            return sentence(reason)
        default:
            break
        }
        if let text = (error as? LocalizedError)?.errorDescription { return sentence(text) }
        // The system describes its own errors well. For ours it would only give a number.
        if error is CustomNSError || type(of: error) is NSError.Type { return error.localizedDescription }
        return sentence(String(describing: error))
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "The reason is unknown." }
        let end = trimmed.last.map { ".!?".contains($0) } == true ? "" : "."
        return first.uppercased() + trimmed.dropFirst() + end
    }
}

extension App.CLIError: LocalizedError {
    var errorDescription: String? { description }
}

extension PngExportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noGPU: return "no Metal GPU is available"
        case .noTex: return "the requested export dimensions are invalid or unsupported"
        case .noCGImage: return "could not create the rendered image"
        case .noPNG: return "could not encode PNG data"
        case .noQueue, .noCommandBuffer: return "could not prepare the Metal export command"
        case .encodeFailed: return "Metal could not encode the export frame"
        case .commandBufferError(let error): return error?.localizedDescription ?? "Metal failed while rendering the export"
        }
    }
}

extension RasterExportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noGPU: return "no Metal GPU is available"
        case .noTex: return "the requested export dimensions are invalid or unsupported"
        case .noCGImage: return "could not create the rendered image"
        case .noContext: return "could not create the export graphics context"
        case .noData: return "could not write export data"
        case .unsupported: return "the requested export format is unsupported"
        case .noQueue, .noCommandBuffer: return "could not prepare the Metal export command"
        case .encodeFailed: return "Metal could not encode the export frame"
        case .commandBufferError(let error): return error?.localizedDescription ?? "Metal failed while rendering the export"
        }
    }
}
