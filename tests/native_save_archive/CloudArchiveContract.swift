import Foundation

@main
struct CloudArchiveContract {
    enum ContractError: Error { case wrongArchive, overwrittenLocalFile, missingFileAccepted }

    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 2 {
            let input = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
            let names = try JSONDecoder().decode([String].self, from: input)
            let report = try JSONEncoder().encode(names.map(cloudSaveFolderName))
            print(String(decoding: report, as: UTF8.self))
            return
        }

        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let cloud = scratch.appendingPathComponent("cloud")
        let game = cloud.appendingPathComponent(cloudSaveFolderName("中文存档"))
        let otherGame = cloud.appendingPathComponent(cloudSaveFolderName("Other game"))
        try files.createDirectory(at: otherGame, withIntermediateDirectories: true)
        let local = scratch.appendingPathComponent("local.zip")
        let restored = scratch.appendingPathComponent("restored.zip")
        let other = otherGame.appendingPathComponent("saves.zip")
        let previous = Data([0, 1, 128, 255])
        let mostRecent = Data([7, 22, 60, 19])
        try previous.write(to: local)
        try previous.write(to: other)
        try copyCloudSaveArchive(upload: true, local: local, game: game)
        try mostRecent.write(to: local)
        try copyCloudSaveArchive(upload: true, local: local, game: game)
        try copyCloudSaveArchive(upload: false, local: restored, game: game)
        guard try Data(contentsOf: restored) == mostRecent,
              try Data(contentsOf: other) == previous else { throw ContractError.wrongArchive }

        do {
            try copyCloudSaveArchive(upload: false, local: restored, game: otherGame)
            throw ContractError.overwrittenLocalFile
        } catch let failure as NSError where failure.code == NSFileWriteFileExistsError {
            guard try Data(contentsOf: restored) == mostRecent else { throw ContractError.overwrittenLocalFile }
        }

        let missing = cloud.appendingPathComponent("missing")
        do {
            try copyCloudSaveArchive(upload: false, local: scratch.appendingPathComponent("missing.zip"), game: missing)
            throw ContractError.missingFileAccepted
        } catch let failure as NSError
            where failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError {}
        print("cloud save archive file coordination passed")
    }
}
