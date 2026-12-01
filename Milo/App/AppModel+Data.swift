import Foundation

extension AppModel {
    /// Erases everything Milo knows: conversations, memories, reminders, documents, appearance and settings.
    /// Models are kept unless `includingModels` (they're large and contain nothing personal).
    func deleteAllData(includingModels: Bool, defaults: UserDefaults = .standard) async throws {
        voice.cancelListening()
        voice.stopSpeaking()
        chat.startNewConversation()
        memory.cancelExtraction()
        for d in documents.documents { documents.delete(d) }
        if let db {
            try await db.writer.erase()
            try AppDatabase.migrator.migrate(db.writer)
        }
        for key in BackupService.settingKeys { defaults.removeObject(forKey: key) }
        if includingModels {
            for m in models.installed { models.delete(m) }
        }
        reloadAll()                       // recreates the default Milo profile
        await reminders.rescheduleAll()   // no reminders left, so this clears their notifications
    }
}
