import Foundation

/// Three-way merge of JSON documents: `base` is the version both sides started
/// from, `ours` and `theirs` are two later versions. A value changed on one
/// side only takes that side's value. A value changed on both sides to
/// different values is a conflict; the merged document then holds `theirs` at
/// that place and the path is listed in `conflicts`.
///
/// Objects are merged key by key. Lists of objects that all have a string
/// `id` are merged item by item, matched by `id` (for example workspaces and
/// instance rules). Other lists of the same length in all three versions are
/// merged position by position. Any other list is one value.
///
/// FreeDesk uses this when Settings has unsaved changes and another program
/// changes the same file: changes to different settings are both kept.
public enum JSONMerge {
    public struct Result: Equatable, Sendable {
        public var value: JSONValue
        public var conflicts: [JSONPath]
    }

    public static func threeWay(base: JSONValue, ours: JSONValue, theirs: JSONValue) -> Result {
        var conflicts: [JSONPath] = []
        let value = merge(base, ours, theirs, .root, &conflicts) ?? theirs
        return Result(value: value, conflicts: conflicts)
    }

    /// `nil` stands for "absent" (a removed key or list item).
    private static func merge(_ b: JSONValue?, _ o: JSONValue?, _ t: JSONValue?, _ path: JSONPath,
                              _ conflicts: inout [JSONPath]) -> JSONValue? {
        if o == t { return o }
        if o == b { return t }
        if t == b { return o }
        switch (b, o, t) {
        case (.object(let bo)?, .object(let oo)?, .object(let to)?):
            return .object(mergeObjects(bo, oo, to, path, &conflicts))
        case (nil, .object(let oo)?, .object(let to)?):
            return .object(mergeObjects(JSONObject(), oo, to, path, &conflicts))
        case (.array(let ba)?, .array(let oa)?, .array(let ta)?):
            if let merged = mergeById(ba, oa, ta, path, &conflicts) { return .array(merged) }
            if ba.count == oa.count, oa.count == ta.count {
                return .array((0..<ba.count).map { i in
                    merge(ba[i], oa[i], ta[i], path.appending(i), &conflicts) ?? ta[i]
                })
            }
        default:
            break
        }
        conflicts.append(path)
        return t
    }

    private static func mergeObjects(_ b: JSONObject, _ o: JSONObject, _ t: JSONObject, _ path: JSONPath,
                                     _ conflicts: inout [JSONPath]) -> JSONObject {
        // Theirs' key order, then keys only ours has (added by ours, or
        // removed by theirs; `merge` decides which).
        var keys = t.keys
        for k in o.keys where !keys.contains(k) { keys.append(k) }
        var out = JSONObject()
        for k in keys {
            if let v = merge(b[k], o[k], t[k], path.appending(k), &conflicts) { out[k] = v }
        }
        return out
    }

    private static func ids(_ list: [JSONValue]) -> [String]? {
        var out: [String] = []
        for item in list {
            guard case .string(let id)? = item["id"] else { return nil }
            out.append(id)
        }
        return Set(out).count == out.count ? out : nil
    }

    private static func mergeById(_ b: [JSONValue], _ o: [JSONValue], _ t: [JSONValue], _ path: JSONPath,
                                  _ conflicts: inout [JSONPath]) -> [JSONValue]? {
        guard let bi = ids(b), let oi = ids(o), let ti = ids(t), !(b.isEmpty && o.isEmpty && t.isEmpty) else { return nil }
        func find(_ list: [JSONValue], _ idList: [String], _ id: String) -> JSONValue? {
            idList.firstIndex(of: id).map { list[$0] }
        }
        func relativeOrder(_ list: [String], _ other: [String]) -> [String] { list.filter { other.contains($0) } }
        let oursReordered = relativeOrder(oi, bi) != relativeOrder(bi, oi)
        let theirsReordered = relativeOrder(ti, bi) != relativeOrder(bi, ti)
        if oursReordered, theirsReordered, relativeOrder(oi, ti) != relativeOrder(ti, oi) { conflicts.append(path) }
        // The order comes from the side that changed it (theirs when both or
        // neither did); items only the other side has are placed after the
        // item that precedes them on that side.
        let useOurs = oursReordered && !theirsReordered
        let primary = useOurs ? oi : ti, secondary = useOurs ? ti : oi
        var order = primary
        for (n, id) in secondary.enumerated() where !order.contains(id) {
            if n > 0, let prev = order.firstIndex(of: secondary[n - 1]) { order.insert(id, at: prev + 1) }
            else { order.insert(id, at: 0) }
        }
        var out: [JSONValue] = []
        for id in order {
            let index = ti.firstIndex(of: id) ?? oi.firstIndex(of: id) ?? 0
            if let v = merge(find(b, bi, id), find(o, oi, id), find(t, ti, id), path.appending(index), &conflicts) {
                out.append(v)
            }
        }
        return out
    }
}
