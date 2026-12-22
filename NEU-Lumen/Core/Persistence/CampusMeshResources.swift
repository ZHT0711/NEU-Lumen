import Foundation

enum CampusMeshResources {
    static func load(campus: Campus? = nil) throws -> CampusMesh {
        let name = "Campus3D" + (campus?.rawValue.capitalized ?? "Floor")
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") ??
                Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Resources") else {
            throw IndoorNavigationError.catalog
        }
        return try CampusMesh(data: Data(contentsOf: url), floor: campus == nil)
    }
}
