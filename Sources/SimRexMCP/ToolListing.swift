import SimRexCore

enum ToolListing {
    static func result(for tools: [ToolSpec]) -> JSONValue {
        ["resultType": "complete", "tools": .array(tools.map(entry)), "ttlMs": 300_000, "cacheScope": "public"]
    }

    private static func entry(_ tool: ToolSpec) -> JSONValue {
        var annotations: JSONValue = [
            "title": .string(tool.title),
            "readOnlyHint": .bool(tool.readOnly),
            "destructiveHint": .bool(tool.destructive),
        ]
        if tool.readOnly { annotations["idempotentHint"] = true }
        return [
            "name": .string(tool.name),
            "title": .string(tool.title),
            "description": .string(tool.description),
            "inputSchema": tool.inputSchema,
            "annotations": annotations,
        ]
    }
}
