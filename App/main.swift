import Foundation

// Worker and CLI subcommands exit before AppKit initializes so no Dock icon appears and all ML memory
// is reclaimed by the kernel when the child process finishes.
if TranscriptionWorker.isWorkerCommand {
    TranscriptionWorker.runWorkerMain()
} else {
    // The proof build's hooks run before the migration, which copies the real app's settings into this bundle ID's domain.
    if HardenedProof.requested { HardenedProof.runMain() }
    // Before anything reads a setting: the models are built when the app struct is, and the command line reads them too.
    #if DEMO_MODE
    DemoMode.prepare()
    #else
    SettingsMigration.run()
    #endif
    if TranscriptionCommandLine.requested {
        TranscriptionCommandLine.runMain()
    } else {
        MeetingRecorderApp.main()
    }
}
