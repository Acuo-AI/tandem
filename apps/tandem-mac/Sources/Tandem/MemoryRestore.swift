import Foundation

extension ChatStore {
    @discardableResult
    func restoreNativeMemory(_ memory: NativeMemoryRecord) -> Bool {
        guard memory.status == .suppressed, let memoryRepository = repository as? any NativeMemoryRepository else { return false }
        do {
            guard let target = memoryRecords.first(where: { $0.id == memory.id }), target.status == .suppressed else { throw NativeMemoryEvidenceError.changed }
            let expected = target
            var restored = target
            restored.status = .approved
            restored.embedding = nil
            restored.updatedAt = Date()
            try memoryRepository.saveMemory(restored, decision: .accepted, note: "Put back in use", expected: expected)
            reloadNativeMemory()
            indexApprovedMemoryIfNeeded()
            return true
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_restore_failed", lead: MemoryScreenCopy.couldntRestore))
            return false
        }
    }
}
