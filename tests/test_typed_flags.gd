extends RefCounted
## Tests for the typed records of a `/flags/?v=4` response.

# Copied unchanged from posthog-sdk-test-harness; SOURCE.json names the release.
const FIXTURES = "res://tests/fixtures/feature_flag_rules_v2/"


static func run(suite: SceneTree) -> void:
	_test_fixtures_are_unchanged(suite)
	await _test_reader_cases(suite)
	await _test_value_cases(suite)
	await _test_unreadable_records(suite)
	await _test_metadata(suite)
	await _test_restart(suite)
	await _test_partial_response(suite)
	await _test_event_matches_older_record(suite)


static func _fixture(name: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(FIXTURES + name))


static func _load(suite: SceneTree, response: Dictionary) -> Node:
	var node: Node = suite.client()
	suite.mock(node)
	await _respond(node, JSON.stringify(response))
	return node


static func _respond(node: Node, body: String) -> void:
	node._flags.transport.responses = [{"body": body}]
	await node.reload_feature_flags()


static func _test_fixtures_are_unchanged(suite: SceneTree) -> void:
	var files: Dictionary = _fixture("SOURCE.json").files
	for name: String in files:
		suite.check(
			FileAccess.get_sha256(FIXTURES + name) == files[name].sha256, name + " is unchanged"
		)


static func _test_reader_cases(suite: SceneTree) -> void:
	var readers := _fixture("readers.json")
	for scenario: Dictionary in readers.cases:
		var body: Dictionary = readers.templates[scenario.template].duplicate(true)
		for pointer: String in scenario.get("remove", []):
			var path := pointer.split("/").slice(1)
			_parent(body, path).erase(path[-1])
		var edits: Dictionary = scenario.get("set", {})
		for pointer: String in edits:
			var path := pointer.split("/").slice(1)
			_parent(body, path)[path[-1]] = edits[pointer]
		var node := await _load(suite, body)
		var expected: Dictionary = scenario.reader
		var flag: PostHogFeatureFlag = node.get_feature_flag(expected.requested_key, false)
		var value: Variant = expected.value
		match expected.error_code:
			"FLAG_NOT_FOUND", "GENERAL":
				value = null
			"PARSE_ERROR":
				value = false
		suite.check(_same(flag.value, value), scenario.id)
		if expected.error_code != null:
			suite.check(not flag.has_payload, scenario.id + " has no payload")
		await suite.dispose(node)


static func _parent(body: Dictionary, path: PackedStringArray) -> Dictionary:
	var target := body
	for name in path.slice(0, -1):
		target = target[name]
	return target


static func _test_value_cases(suite: SceneTree) -> void:
	var node := await _load(suite, {"flags": {}})
	for scenario: Dictionary in _fixture("v2_value_evaluation.json").cases:
		if scenario.expected.status != "success":
			continue
		var value: Variant = scenario.expected.value
		if value is float and value == floorf(value):
			# Godot writes the largest integers exactly only as an int.
			value = int(value)
		var record := {
			"value": value, "metadata": {"id": 401, "config_version": 2, "payload": null}
		}
		await _respond(node, JSON.stringify({"flags": {"garden": record}}))
		var flag: PostHogFeatureFlag = node.get_feature_flag("garden", false)
		suite.check(_same(flag.value, scenario.legacy.value), scenario.id)
		suite.check(_same(flag.payload, scenario.legacy.payload), scenario.id + " payload")
	await suite.dispose(node)


# Comparing two types with == is an error in GDScript.
static func _same(first: Variant, second: Variant) -> bool:
	return typeof(first) == typeof(second) and first == second


static func _test_unreadable_records(suite: SceneTree) -> void:
	var node := await _load(suite, {"flags": {}})
	for record: String in [
		"null",
		'"on"',
		"[]",
		'{"value":[1]}',
		'{"value":1e400}',
		'{"value":{"nested":1e400}}',
		'{"value":true,"key":1}',
		'{"value":true,"failed":"no"}',
		'{"value":true,"reason":"text"}',
		'{"value":true,"reason":{"code":1}}',
		'{"value":true,"reason":{"condition_index":0.5}}',
		'{"value":true,"reason":{"description":false}}',
		'{"value":true,"metadata":[]}',
		'{"value":true,"metadata":{"id":"1"}}',
		'{"value":true,"metadata":{"version":1.5}}',
		'{"value":true,"metadata":{"description":1}}',
		'{"value":true,"metadata":{"has_experiment":1}}',
		'{"value":true,"metadata":{"config_version":"2"}}',
		'{"value":true,"metadata":{"rule_type":1}}',
		'{"value":true,"metadata":{"rule_id":1}}',
		'{"value":true,"metadata":{"variant_key":1}}',
		'{"value":true,"metadata":{"forced_variant":"yes"}}',
		'{"value":true,"metadata":{"experiment_id":"9"}}',
		'{"value":true,"metadata":{"id":1e400}}',
		'{"value":true,"metadata":{"payload":{"nested":1e400}}}',
	]:
		await _respond(node, '{"flags":{"garden":%s,"sibling":{"value":"blue"}}}' % record)
		var flag: PostHogFeatureFlag = node.get_feature_flag("garden", false)
		suite.check(_same(flag.value, false), record + " reads as disabled")
		suite.check(
			node.get_feature_flag("sibling", false).get_variant() == "blue",
			record + " leaves other flags readable"
		)
	await suite.dispose(node)


static func _test_metadata(suite: SceneTree) -> void:
	var metadata := {"id": 12, "version": 8, "description": "Layout", "has_experiment": true}
	var rule := {
		"config_version": 2,
		"rule_type": "experiment",
		"rule_id": "rule-1",
		"variant_key": "test",
		"forced_variant": true
	}
	var sent := metadata.merged(rule).merged({"payload": '{"a":1}', "experiment_id": 9})
	var node := await _load(
		suite,
		{
			"flags":
			{
				"garden": {"value": "blue", "metadata": sent},
				"size": {"value": 2.5, "metadata": {"payload": "9"}}
			}
		}
	)
	suite.check(node._flags.transport.calls[0].path == "/flags/?v=4", "requests v=4")
	var flag: PostHogFeatureFlag = node.get_feature_flag("garden", false)
	suite.check(flag.payload.a == 1, "payload of a string value")
	suite.check(
		flag.metadata.keys() == ["id", "version", "description", "has_experiment", "payload"],
		"rule metadata is not exposed"
	)
	var stored: Dictionary = node._flags._cache.flags.garden
	suite.check(
		stored.value == "blue" and stored.metadata.rule_id == "rule-1", "rule metadata is kept"
	)
	suite.check(_same(node.get_feature_flag_payload("size"), 2.5), "a number is its own payload")
	await suite.dispose(node)


static func _test_restart(suite: SceneTree) -> void:
	var settings: PostHogConfig = suite.config()
	settings.persistence = true
	settings.storage_path = suite._test_path + "-typed"
	var node: Node = suite.client(settings)
	suite.mock(node)
	var flags := {
		"text": {"value": "blue", "metadata": {"payload": "1"}},
		"none": {"value": null},
		"object": {"value": {"columns": 2.0}},
		"number": {"value": 3.141592653589793},
		"large": {"value": 9007199254740991},
		"failed": {"value": "blue", "failed": true},
		"unreadable": {"value": []}
	}
	await _respond(node, JSON.stringify({"flags": flags}, "", true, true))
	for restarted in [false, true]:
		if restarted:
			await suite.dispose(node)
			node = suite.client(settings)
		var label := " after restart" if restarted else ""
		var text: PostHogFeatureFlag = node.get_feature_flag("text", false)
		suite.check(text.value == "blue" and _same(text.payload, 1.0), "string value" + label)
		suite.check(
			_same(node.get_feature_flag("none", false).value, false), "null is disabled" + label
		)
		var object: PostHogFeatureFlag = node.get_feature_flag("object", false)
		suite.check(
			_same(object.value, true) and object.payload == {"columns": 2.0}, "object value" + label
		)
		suite.check(
			_same(node.get_feature_flag_payload("number"), 3.141592653589793),
			"number value" + label
		)
		suite.check(
			int(node.get_feature_flag_payload("large")) == 9007199254740991, "large number" + label
		)
		object.payload.columns = 9
		object.metadata.payload = null
		suite.check(
			node.get_feature_flag_payload("object") == {"columns": 2.0},
			"changing a returned flag leaves the cache alone" + label
		)
		suite.check(
			not node.get_feature_flag("failed", false).has_value, "failed has no value" + label
		)
		suite.check(
			_same(node.get_feature_flag("unreadable", false).value, false),
			"unreadable is disabled" + label
		)
	await suite.dispose(node)


static func _test_partial_response(suite: SceneTree) -> void:
	var blue := {"value": "blue", "metadata": {"payload": "1"}}
	var node := await _load(suite, {"flags": {"failed": blue, "unreadable": blue, "absent": blue}})
	var flags := {"failed": {"value": "red", "failed": true}, "unreadable": {"value": []}}
	await _respond(node, JSON.stringify({"errorsWhileComputingFlags": true, "flags": flags}))
	for key: String in ["failed", "absent"]:
		var kept: PostHogFeatureFlag = node.get_feature_flag(key, false)
		suite.check(kept.get_variant() == "blue" and _same(kept.payload, 1.0), key + " is kept")
	var replaced: PostHogFeatureFlag = node.get_feature_flag("unreadable", false)
	suite.check(
		_same(replaced.value, false) and not replaced.has_payload, "unreadable replaces the cache"
	)
	await suite.dispose(node)


static func _test_event_matches_older_record(suite: SceneTree) -> void:
	var shared := {
		"reason": {"code": "condition_match", "condition_index": 0, "description": "Matched"},
		"metadata": {"id": 5, "version": 3, "description": null, "payload": null}
	}
	var events: Array[Dictionary] = []
	for value: Dictionary in [{"enabled": true, "variant": "blue"}, {"value": "blue"}]:
		var node := await _load(suite, {"flags": {"garden": value.merged(shared)}})
		node.get_feature_flag("garden")
		var sent: Dictionary = node._queue.events.back().properties
		var event := {}
		for name: String in sent:
			if name.begins_with("$feature_flag"):
				event[name] = sent[name]
		event.metadata = node.get_feature_flag("garden", false).metadata
		events.append(event)
		await suite.dispose(node)
	suite.check(events[1]["$feature_flag_reason"] == "Matched", "event has the reason")
	suite.check(events[0] == events[1], "typed and older records give the same event and metadata")
