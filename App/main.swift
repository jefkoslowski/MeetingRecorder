import Foundation

// Worker and CLI subcommands exit before AppKit initializes so no Dock icon appears and all ML memory
// is reclaimed by the kernel when the child process finishes.
if TranscriptionWorker.isWorkerCommand {
    TranscriptionWorker.runWorkerMain()
} else if TranscriptionCommandLine.requested {
    TranscriptionCommandLine.runMain()
} else {
    MeetingRecorderApp.main()
}
