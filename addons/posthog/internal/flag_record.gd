extends RefCounted
## Reads the flag records of a `/flags/?v=4` response.
##
## A typed record carries one `value` (boolean, string, number, object or null) instead of
## `enabled` and `variant`. The flag getters and events read those, so they are derived from it.
##
## Numbers that are not finite make a record unreadable too, because the cache can't store them.

const Utils = preload("utils.gd")
const METADATA_FIELDS = {
	"id": TYPE_INT,
	"version": TYPE_INT,
	"description": TYPE_STRING,
	"has_experiment": TYPE_BOOL,
}
## Kept with the flag, but not exposed in `PostHogFeatureFlag.metadata`.
const RULE_FIELDS = {
	"config_version": TYPE_INT,
	"rule_type": TYPE_STRING,
	"rule_id": TYPE_STRING,
	"variant_key": TYPE_STRING,
	"forced_variant": TYPE_BOOL,
}
const REASON_FIELDS = {
	"code": TYPE_STRING,
	"condition_index": TYPE_INT,
	"description": TYPE_STRING,
}


## Returns the form in which a record is cached. An older record, which has no `value`, is
## returned as is. A record with a known field of the wrong JSON type can't be read and becomes
## a disabled flag, so that it doesn't affect the other flags.
static func read(key: String, record: Variant) -> Dictionary:
	if record is Dictionary and not record.has("value"):
		return record
	if not _is_readable(record):
		return {"key": key, "enabled": false}
	var failed: bool = record.get("failed") == true
	var value: Variant = null if failed else record.value
	var result := {"key": key, "value": value, "enabled": value is not bool and value != null}
	if value is bool:
		result.enabled = value
	elif value is String:
		result.variant = value
	if failed:
		result.failed = true
	if record.get("reason") is Dictionary:
		result.reason = _pick(record.reason, REASON_FIELDS)
	var sent: Dictionary = record.metadata if record.get("metadata") is Dictionary else {}
	result.metadata = _pick(sent, METADATA_FIELDS)
	result.metadata.merge(_pick(sent, RULE_FIELDS))
	if value is float or value is int or value is Dictionary:
		# The value is its own payload, and one sent beside it is ignored.
		result.metadata["payload"] = _to_json(value)
	elif not failed and sent.has("payload"):
		result.metadata["payload"] = sent.payload
	return result


## The metadata of a cached record that `PostHogFeatureFlag` exposes.
static func public_metadata(details: Dictionary) -> Dictionary:
	if not details.get("metadata") is Dictionary:
		return {}
	var metadata: Dictionary = details.metadata.duplicate(true)
	if details.has("value"):
		for field in RULE_FIELDS:
			metadata.erase(field)
	return metadata


static func _is_readable(record: Variant) -> bool:
	if not record is Dictionary:
		return false
	if record.value is Array or not Utils.is_json(record.value):
		return false
	if not _has_types(
		record,
		{
			"key": TYPE_STRING,
			"failed": TYPE_BOOL,
			"reason": TYPE_DICTIONARY,
			"metadata": TYPE_DICTIONARY,
		}
	):
		return false
	var metadata: Variant = record.get("metadata")
	return (
		(record.get("reason") == null or _has_types(record.reason, REASON_FIELDS))
		and (
			metadata == null
			or (
				_has_types(metadata, METADATA_FIELDS)
				and _has_types(metadata, RULE_FIELDS)
				and _has_types(metadata, {"experiment_id": TYPE_INT})
				and Utils.is_json(metadata.get("payload"))
			)
		)
	)


# An absent field and a null field mean the same.
static func _has_types(object: Dictionary, fields: Dictionary) -> bool:
	for field: String in fields:
		var value: Variant = object.get(field)
		if value == null or typeof(value) == fields[field]:
			continue
		# JSON numbers are parsed as floats.
		if fields[field] == TYPE_INT and value is float and _is_integral(value):
			continue
		return false
	return true


static func _pick(object: Dictionary, fields: Dictionary) -> Dictionary:
	var result := {}
	for field: String in fields:
		if object.has(field):
			result[field] = object[field]
	return result


static func _is_integral(number: float) -> bool:
	return is_finite(number) and number == floorf(number)


static func _to_json(value: Variant) -> String:
	var written: Variant = _with_integers(value)
	var json := JSON.stringify(written, "", false)
	# By default, Godot writes only 15 digits of a number.
	return json if JSON.parse_string(json) == value else JSON.stringify(written, "", false, true)


# Godot parses 9007199254740991 exactly, but not the 9007199254740991.0 that it writes.
static func _with_integers(value: Variant) -> Variant:
	if value is float and _is_integral(value) and absf(value) < 9e18:
		return int(value)
	if value is Array:
		return value.map(_with_integers)
	if value is Dictionary:
		var result := {}
		for key: String in value:
			result[key] = _with_integers(value[key])
		return result
	return value
