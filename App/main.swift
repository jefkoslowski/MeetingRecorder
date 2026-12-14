import Foundation

// Worker and CLI subcommands exit before AppKit initializes so no Dock icon appears and all ML memory
// is reclaimed by the kernel when the child process finishes.
if TranscriptionWorker.isWorkerCommand {
    TranscriptionWorker.runWorkerMain()
} else {
    // Before anything reads a setting: the models are built when the app struct is, and the command line reads them too.
    SettingsMigration.run()
    if HardenedProof.requested {
        HardenedProof.runMain()
    } else if TranscriptionCommandLine.requested {
        TranscriptionCommandLine.runMain()
    } else {
        MeetingRecorderApp.main()
    }
}
