import Foundation

/// The XML parts of an Office document. Names are compared without their prefix, as programs choose those freely.
enum OfficeXML {
    static func parse(_ data: Data, name: String) throws -> XMLDocument {
        guard let document = try? XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever]), document.dtd == nil, document.rootElement() != nil else {
            throw NativeFailure.refused("\(name) in the document cannot be read.")
        }
        return document
    }

    static func data(_ document: XMLDocument) -> Data { document.xmlData(options: .nodePreserveAll) }

    /// Reads a part that has to be there.
    static func part(_ name: String, in package: ZipPackage) throws -> XMLDocument {
        guard let data = try package.contents(name) else { throw NativeFailure.refused("The document has no \(name).") }
        return try parse(data, name: name)
    }

    /// Identifier to path, for the parts that `name` refers to.
    static func relations(of name: String, in package: ZipPackage) throws -> [String: String] {
        let folder = (name as NSString).deletingLastPathComponent, file = (name as NSString).lastPathComponent
        guard let data = try package.contents("\(folder)/_rels/\(file).rels"), let root = try parse(data, name: name).rootElement() else { return [:] }
        return Dictionary(root.all("Relationship").compactMap { relation in
            guard let id = relation.value("Id"), let target = relation.value("Target"), relation.value("TargetMode") != "External" else { return nil }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : URL(fileURLWithPath: "/\(folder)/\(target)").standardized.path.dropFirst().description
            return (id, path)
        }, uniquingKeysWith: { $1 })
    }

    /// Refuses documents whose change would break something that Zeus cannot repair.
    static func checkMayChange(_ package: ZipPackage) throws {
        if package.names.contains(where: { $0.hasPrefix("_xmlsignatures/") }) { throw NativeFailure.refused("The document is signed, and a change would break the signature. Nothing was changed.") }
    }
}

extension XMLElement {
    var elements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    /// The attribute, whatever its prefix.
    func value(_ name: String) -> String? { attributes?.first { $0.localName == name }?.stringValue }

    func first(_ name: String) -> XMLElement? { elements.first { $0.localName == name } }

    /// Every element of this name below this one, in reading order.
    func all(_ name: String) -> [XMLElement] { elements.flatMap { ($0.localName == name ? [$0] : []) + $0.all(name) } }

    /// The elements around it, from the inside out.
    var around: [XMLElement] { sequence(first: parent as? XMLElement) { $0?.parent as? XMLElement }.prefix { $0 != nil }.compactMap { $0 } }

    /// A new element with the same prefix as this one.
    func sibling(_ name: String, text: String? = nil) -> XMLElement {
        let element = XMLElement(name: prefix.map { $0.isEmpty ? name : "\($0):\(name)" } ?? name, uri: uri)
        if let text { element.stringValue = text }
        return element
    }

    func set(_ name: String, _ value: String?) {
        removeAttribute(forName: attributes?.first { $0.localName == name }?.name ?? name)
        if let value, let attribute = XMLNode.attribute(withName: name, stringValue: value) as? XMLNode { addAttribute(attribute) }
    }
}
