import Foundation

extension PrivateDocument {
    static let bind: String? = {
        guard let url = TandemResources.bundle?.resourceURL?.appendingPathComponent("Chrome/PrivateForm.js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return source + """

        globalThis.binding = tandemPrivateForm(values.live === 'yes', values.goal)
        globalThis.valid = binding.valid
        globalThis.deliver = binding.deliver
        globalThis.pack = binding.pack
        return JSON.stringify(binding.page)
        """
    }()
}
