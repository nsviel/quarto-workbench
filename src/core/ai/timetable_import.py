"""Structured occurrences and deterministic planning for timetable imports."""

from datetime import date, datetime, time, timedelta
import hashlib
import json
import re
import unicodedata
from typing import NamedTuple

from assistant_protocol import RequestError


LEGACY_FIELDS = ("title", "start", "end", "group", "location", "source")
FIELDS = (*LEGACY_FIELDS, "type")
TEACHING_TYPES = {
    "cm": "CM", "cours magistral": "CM",
    "td": "TD", "travaux dirigés": "TD",
    "tp": "TP", "travaux pratiques": "TP",
}
TYPE_IN_TITLE = re.compile(r"\b(?:CM|TD|TP|cours magistral|travaux dirigés|travaux pratiques)\b", re.I)
MAX_PAUSE_MINUTES = 30
OCCURRENCE_SCHEMA = {
    "type": "object", "required": ["occurrences"], "additionalProperties": False,
    "properties": {"occurrences": {"type": "array", "items": {
        "type": "object", "required": list(FIELDS), "additionalProperties": False,
        "properties": {field: {"type": "string"} for field in FIELDS},
    }}},
}


def key(value):
    return " ".join(unicodedata.normalize("NFC", value).casefold().split())


def group_key(value):
    normalized = key(value)
    for prefix in ("group ", "groupe "):
        if normalized.startswith(prefix):
            return normalized[len(prefix):]
    return normalized


def type_in_title(title):
    types = {TEACHING_TYPES[key(match[0])] for match in TYPE_IN_TITLE.finditer(title)}
    return next(iter(types)) if len(types) == 1 else ""


def session_type(row):
    explicit = key(row.get("type", ""))
    return TEACHING_TYPES.get(explicit, explicit) if explicit else type_in_title(row["title"])


def subject_title(title, kind):
    if kind and kind == type_in_title(title):
        return " ".join(TYPE_IN_TITLE.sub(" ", title).strip(" ·-–—()[]").split()) or title
    return title


def occurrence_id(identity):
    return hashlib.sha256(json.dumps(identity).encode()).hexdigest()[:24]


def time_span(row):
    try:
        begin, end = [datetime.fromisoformat(row[field]) for field in ("start", "end")]
    except ValueError:
        return None
    if begin.utcoffset() is None or end.utcoffset() is None or end <= begin:
        return None
    return begin, end


def structured_rows(batch):
    """Read tables with unambiguous columns, using the same rows across fragments."""
    if not isinstance(batch, dict) or not batch.get("sheets"):
        return None
    labels = {"title": "title", "titre": "title", "start": "start", "début": "start",
              "end": "end", "fin": "end", "group": "group", "groupe": "group",
              "location": "location", "lieu": "location", "type": "type",
              "session type": "type", "type de séance": "type"}
    occurrences = []
    for sheet in batch["sheets"]:
        rows = {}
        for cell in sheet["cells"]:
            column, number = re.fullmatch(r"([A-Z]+)([1-9][0-9]*)", cell["cell"]).groups()
            rows.setdefault(int(number), {})[column] = cell.get("value")
        if not rows:
            return None
        if sheet.get("firstRowContext"):
            header = {re.match(r"[A-Z]+", cell["cell"])[0]: cell.get("value")
                      for cell in sheet["firstRowContext"]}
        else:
            header = rows.pop(min(rows))
        columns = {column: labels.get(key(value)) for column, value in header.items() if isinstance(value, str)}
        if not {"title", "start", "end"} <= set(columns.values()) or (
                len(columns) != len(header) or None in columns.values()
                or len(set(columns.values())) != len(columns)):
            return None
        for number, row in sorted(rows.items()):
            if set(row) - columns.keys() or any(not isinstance(value, str) for value in row.values()):
                return None
            values = {field: "" for field in FIELDS}
            values.update({columns[column]: value for column, value in row.items()})
            values["source"] = f'{sheet["name"]}!{number}'
            if not values["title"].strip() or time_span(values) is None:
                return None
            occurrences.append(values)
    return {"occurrences": occurrences}


def register(registry, result):
    occurrences = result.get("occurrences")
    if not isinstance(occurrences, list):
        raise RequestError("The provider returned an invalid timetable.")
    for row in occurrences:
        if (not isinstance(row, dict) or set(row) not in (set(FIELDS), set(LEGACY_FIELDS))
                or any(not isinstance(value, str) or len(value) > 500 for value in row.values())
                or len(row.get("type", "")) > 80):
            raise RequestError("The provider returned an invalid timetable occurrence.")
        row = {field: value.strip() for field, value in row.items()}
        span = time_span(row)
        if not row["title"] or not row["source"] or span is None:
            raise RequestError("A timetable occurrence has no source or valid time span.")
        begin, end = span
        identity = [key(row["title"]), begin.timestamp(), end.timestamp(), group_key(row["group"])]
        # Preserve the identity of rows from older checkpoints when the title already
        # carries the type. Explicit types in their own column distinguish otherwise equal rows.
        kind = session_type(row)
        if kind != type_in_title(row["title"]):
            identity.append(kind)
        identifier = occurrence_id(identity)
        previous = registry.get(identifier)
        if previous is None:
            registry[identifier] = dict(row, source=[row["source"]])
            continue
        locations = {value for value in (previous["location"], row["location"]) if value}
        if len({key(value) for value in locations}) > 1:
            raise RequestError("Two copies of a timetable occurrence disagree on its location.")
        # Choose the same display row and source order regardless of batch order.
        canonical = min((previous, row), key=lambda value: (
            value["title"], value["group"], value["start"], value["end"], value.get("type", "")))
        registry[identifier] = dict(canonical, location=min(locations, default=""),
                                    source=sorted({*previous["source"], row["source"]}))


RULE_FIELDS = {"group", "title", "date", "weekday", "action", "destination"}
WEEKDAYS = ("MO", "TU", "WE", "TH", "FR", "SA", "SU")


FILTER_FIELDS = {"startDate", "endDate", "weekdays", "fromTime", "toTime",
                 "calendar", "subject", "title", "occurrence"}
MONTHS = (
    "janvier january", "février fevrier february", "mars march", "avril april",
    "mai may", "juin june", "juillet july", "août aout august", "septembre september",
    "octobre october", "novembre november", "décembre decembre december",
)
MONTH_NUMBERS = {name: index for index, names in enumerate(MONTHS, 1) for name in names.split()}
MONTH_PATTERN = "|".join(MONTH_NUMBERS)


def explicit_month(instruction):
    """Recognize common explicit single-month restrictions independently of routing."""
    match = re.search(
        rf"\b(?:uniquement|seulement|only)\s+(?:(?:les|des|du|de|d[’']|en|mois|créneaux|cours|séances|ceux|prévus|prévues|in|for|the|slots|events|of)\s+)*"
        rf"({MONTH_PATTERN})\b(?:\s+(\d{{4}})\b)?", key(instruction))
    if not match:
        match = re.search(rf"\b({MONTH_PATTERN})(?:\s+(\d{{4}}))?\s+(?:uniquement|seulement|only)\b",
                          key(instruction))
    return [MONTH_NUMBERS[match[1]], int(match[2]) if match[2] else None] if match else None


def normalize_filters(filters):
    if not isinstance(filters, dict) or set(filters) - FILTER_FIELDS or any(
            not isinstance(value, str) or len(value) > 160 for value in filters.values()):
        raise RequestError("Invalid timetable filters.")
    filters = {field: value.strip() for field, value in filters.items() if value.strip()}
    try:
        for field in ("startDate", "endDate"):
            if field in filters and date.fromisoformat(filters[field]).isoformat() != filters[field]:
                raise ValueError
        for field in ("fromTime", "toTime"):
            if field in filters:
                if not re.fullmatch(r"[0-9]{2}:[0-9]{2}", filters[field]):
                    raise ValueError
                time.fromisoformat(filters[field])
        if (filters.get("startDate", "") >= filters.get("endDate", "9999")
                or filters.get("fromTime", "") >= filters.get("toTime", "24:00")):
            raise ValueError
        if "weekdays" in filters and not set(filters["weekdays"].split(",")) <= set(WEEKDAYS):
            raise ValueError
        if "occurrence" in filters:
            if date.fromisoformat(filters["occurrence"]).isoformat() != filters["occurrence"]:
                raise ValueError
    except ValueError as error:
        raise RequestError("Invalid timetable period, weekday, time or occurrence.") from error
    return filters


def inside_window(choices, start, end):
    filters = choices.get("filters", {})
    start_day, end_day = start.date().isoformat(), end.date().isoformat()
    end_midnight = end.time() == time.min
    last_day = ((end.date() - timedelta(days=1)).isoformat()
                if end_midnight else end_day)
    month = choices.get("month")
    if month:
        month_number, year = month
        if any(value.month != month_number or (year is not None and value.year != year)
               for value in (start.date(), date.fromisoformat(last_day))):
            return False
    return (start_day >= filters.get("startDate", "") and last_day < filters.get("endDate", "9999")
            and ("weekdays" not in filters or WEEKDAYS[start.weekday()] in filters["weekdays"].split(","))
            and ("occurrence" not in filters or start_day == filters["occurrence"])
            and start.time() >= time.fromisoformat(filters.get("fromTime", "00:00"))
            and ("toTime" not in filters or (start_day == end_day and end.time() <= time.fromisoformat(filters["toTime"]))))


def matches_filters(choices, row, destination, start, end):
    filters = choices.get("filters", {})
    return (inside_window(choices, start, end)
            and ("calendar" not in filters or key(destination) == key(filters["calendar"]))
            and ("title" not in filters or key(row["title"]) == key(filters["title"]))
            and ("subject" not in filters or key(subject_title(row["title"], session_type(row))) == key(filters["subject"])))


def apply_choices(state, change, instruction=""):
    """Apply validated changes once, keeping the order of explicitly stated exceptions."""
    if not isinstance(change, dict):
        raise RequestError("Invalid timetable choices.")
    choices = dict(state["choices"])
    filters = normalize_filters(change.get("filters", {}))
    choices["filters"] = dict(choices.get("filters", {}), **filters)
    normalize_filters(choices["filters"])
    month = explicit_month(instruction)
    if month:
        choices["month"] = month
    for field in ("destination", "group", "unlabelledGroup"):
        value = change.get(field, "")
        if not isinstance(value, str) or len(value) > 160:
            raise RequestError("Invalid timetable choice.")
        if value.strip():
            choices[field] = value.strip()

    pause = change.get("groupingPause", -2)
    if type(pause) is not int or not -2 <= pause <= MAX_PAUSE_MINUTES:
        raise RequestError("Invalid timetable grouping pause.")
    if pause != -2:
        choices["groupingPause"] = pause

    rules = change.get("rules", [])
    reset = change.get("resetRules", False)
    if not isinstance(reset, bool) or not isinstance(rules, list) or len(rules) > 64:
        raise RequestError("Invalid timetable exceptions.")
    existing = [] if reset else list(choices.get("rules", []))
    for rule in rules:
        if not isinstance(rule, dict) or set(rule) != RULE_FIELDS or any(
                not isinstance(value, str) or len(value) > 160 for value in rule.values()):
            raise RequestError("Invalid timetable exception.")
        rule = {field: value.strip() for field, value in rule.items()}
        action = rule["action"]
        if (action not in ("include", "exclude", "route") or
                bool(rule["destination"]) != (action == "route") or
                not any(rule[field] for field in ("group", "title", "date", "weekday")) or
                rule["weekday"] not in ("", *WEEKDAYS)):
            raise RequestError("Invalid timetable exception selector.")
        if rule["date"]:
            try:
                if datetime.fromisoformat(rule["date"]).date().isoformat() != rule["date"]:
                    raise ValueError
            except ValueError as error:
                raise RequestError("Invalid date for a timetable exception.") from error
        if rule in existing:
            existing.remove(rule)
        existing.append(rule)
    if len(existing) > 64:
        raise RequestError("Too many active timetable exceptions.")
    choices["rules"] = existing

    declarations = change.get("calendars", [])
    if not isinstance(declarations, list) or len(declarations) > 16:
        raise RequestError("Invalid timetable calendar declarations.")
    calendars = dict(choices.get("calendars", {}))
    for calendar in declarations:
        if (not isinstance(calendar, dict) or set(calendar) != {"name", "color"}
                or not isinstance(calendar["name"], str) or not 1 <= len(calendar["name"].strip()) <= 120
                or not isinstance(calendar["color"], str) or not re.fullmatch(r"#[a-fA-F0-9]{6}", calendar["color"])):
            raise RequestError("Invalid new timetable calendar.")
        name = calendar["name"].strip()
        calendars[key(name)] = {"name": name, "color": calendar["color"].lower()}
    if len(calendars) > 16:
        raise RequestError("Too many new timetable calendars.")
    choices["calendars"] = calendars
    state["choices"] = choices


def matches(rule, row, group, start):
    return ((not rule["group"] or group_key(rule["group"]) == group)
            and (not rule["title"] or key(rule["title"]) == key(row["title"]))
            and (not rule["date"] or rule["date"] == start.date().isoformat())
            and (not rule["weekday"] or rule["weekday"] == WEEKDAYS[start.weekday()]))


class Slot(NamedTuple):
    identifier: str
    row: dict
    destination: str | None
    group: str
    start: datetime
    end: datetime


def grouped_slots(slots, pause):
    """Build chains from all occurrences, retaining excluded and ambiguous intervals as barriers."""
    if pause < 0:
        yield from ([slot] for slot in slots if slot.destination is not None)
        return
    buckets = {}
    for slot in slots:
        _, row, destination, group, start, end = slot
        kind = session_type(row)
        if not kind or start.date() != end.date() or start.utcoffset() != end.utcoffset():
            if destination is not None:
                yield [slot]
            continue
        subject = key(subject_title(row["title"], kind))
        buckets.setdefault((start.date(), start.utcoffset(), group, kind, subject), []).append(slot)

    for bucket in buckets.values():
        # Overlapping candidates for the same teaching identity have no unambiguous successor.
        clusters = []
        for slot in bucket:
            if clusters and slot.start < clusters[-1][1]:
                cluster, end = clusters[-1]
                cluster.append(slot)
                clusters[-1] = (cluster, max(end, slot.end))
            else:
                clusters.append(([slot], slot.end))
        chain = []
        for cluster, _ in clusters:
            slot = cluster[0]
            if chain:
                last = chain[-1]
                if (len(cluster) > 1 or slot.destination != last.destination
                        or key(slot.row["location"]) != key(last.row["location"])
                        or (slot.start - last.end).total_seconds() > pause * 60):
                    yield chain
                    chain = []
            if len(cluster) > 1:
                yield from ([item] for item in cluster if item.destination is not None)
            elif slot.destination is not None:
                chain.append(slot)
        if chain:
            yield chain


def duration_text(seconds):
    hours, seconds = divmod(seconds, 3600)
    minutes, seconds = divmod(seconds, 60)
    return " ".join(f"{value:g} {unit}" for value, unit in
                    ((hours, "h"), (minutes, "min"), (seconds, "s")) if value) or "0 min"


def plan(state, context):
    choices = state["choices"]
    rows = state["occurrences"]
    group = group_key(choices.get("group", ""))
    default_group = group_key(choices.get("unlabelledGroup", ""))
    calendars = {}
    for calendar in context.get("calendars", []):
        calendars.setdefault(key(calendar["name"]), []).append(calendar["calendar"])

    questions = []
    result = {"answer": "", "events": [], "questions": questions, "calendarCreations": [],
              "calendarUpdates": [], "calendarDeletions": [], "bulk": {"operation": ""}}
    slots = []
    missing = set()
    declarations = choices.get("calendars", {})
    new_destinations = set()
    eligible_groups = set()
    years = set()
    ordered = sorted(rows.items(), key=lambda item: (datetime.fromisoformat(item[1]["start"]), item[0]))
    for identifier, row in ordered:
        start, end = time_span(row)
        occurrence_group = group_key(row["group"]) or default_group
        included = not (group and group != "*" and occurrence_group and occurrence_group != group)
        destination = choices.get("destination") or choices.get("filters", {}).get("calendar", "")
        for rule in choices.get("rules", []):
            if matches(rule, row, occurrence_group, start):
                if rule["action"] == "route":
                    destination = rule["destination"]
                else:
                    included = rule["action"] == "include"
        if not matches_filters(choices, row, destination, start, end):
            included = False
        elif row["group"]:
            eligible_groups.add(row["group"])
        if included:
            years.add(start.year)
        if not included:
            slots.append(Slot(identifier, row, None, occurrence_group, start, end))
            continue
        name = key(destination)
        aliases = calendars.get(name, [])
        if len(aliases) > 1 or (not aliases and name not in declarations):
            missing.add(destination)
        elif not aliases:
            new_destinations.add(name)
        slots.append(Slot(identifier, row, name, occurrence_group, start, end))

    groups = sorted(eligible_groups)
    if (groups and not group) or (groups and group and group != "*" and group not in {
            *(group_key(value) for value in groups), default_group}):
        choices_list = list(groups)
        if default_group and default_group not in {group_key(value) for value in groups}:
            choices_list.append(choices["unlabelledGroup"])
        questions.append("Which group should be imported (" + ", ".join(choices_list) + ", or all groups)?")

    if choices.get("month") and choices["month"][1] is None and len(years) > 1:
        questions.append("Which year should be imported (" + ", ".join(map(str, sorted(years))) + ")?")
    if "" in missing:
        questions.append("Which calendar should receive the timetable?")
    if missing - {""}:
        names = ", ".join(sorted(missing - {""}))
        questions.append(f"Which existing or new calendar should receive each of these assignments: {names[:450]}?")
    if questions:
        return result

    new_aliases = {}
    for name in sorted(new_destinations):
        result["calendarCreations"].append(declarations[name])
        new_aliases[name] = f'N{len(result["calendarCreations"])}'
    chains = sorted(grouped_slots(slots, choices.get("groupingPause", -1)),
                    key=lambda chain: (chain[0].start, chain[0].identifier))
    for chain in chains:
        identifier, row, name, _, start, _ = chain[0]
        title = row["title"]
        kind = session_type(row)
        standard_type = kind if kind in TEACHING_TYPES.values() else ""
        if row.get("type") and kind != type_in_title(title):
            label = standard_type or row["type"]
            if not re.search(rf"\b{re.escape(key(label))}\b", key(title)):
                title += " · " + label
        if row["group"] and key(row["group"]) not in key(title).split():
            title += " · " + row["group"]
        alias = (calendars.get(name) or [new_aliases.get(name)])[0]
        references = sorted({source for slot in chain for source in slot.row["source"]})
        draft = {
            "operation": "create", "calendar": alias, "target": "",
            "title": title, "start": row["start"], "end": chain[-1].row["end"], "allDay": False,
            "source": ", ".join(references)[:500], "location": row["location"],
            "courseName": subject_title(row["title"], kind), "courseType": standard_type,
            "teachingGroup": row["group"] or choices.get("unlabelledGroup", ""),
            "occurrenceId": identifier,
        }
        if len(chain) > 1:
            members = [slot.identifier for slot in chain]
            taught = sum((slot.end - slot.start).total_seconds() for slot in chain)
            span = (chain[-1].end - start).total_seconds()
            draft.update(occurrenceId=occurrence_id(["grouped", members]), memberOccurrences=members,
                         teachingBreakSeconds=round(span - taught), noteAction="replace", note=f"Source teaching time: {duration_text(taught)} · "
                         f"Source time span: {duration_text(span)} · Breaks: {duration_text(span - taught)}")
        result["events"].append(draft)
    count = sum(map(len, chains))
    result["selectionSummary"] = f"{count} occurrences retained, {len(rows) - count} excluded."
    result["answer"] = result["selectionSummary"]
    if len(chains) < count:
        result["answer"] += f" Proposed as {len(chains)} events after grouping."
    return result


def verify_review(cache, operations):
    projection = cache.get("constraintProjection")
    if projection is None:
        return
    planned = {draft["occurrenceId"]: draft for draft in projection["events"]}
    destinations = projection["calendarIds"]
    seen = set()
    for draft in operations:
        if not draft.get("included") or draft.get("saved"):
            continue
        if draft.get("operation") == "create-calendar":
            if not any(key(draft.get("title", "")) == key(calendar["name"])
                       for calendar in projection["newCalendars"]):
                raise RequestError("The new destination no longer matches the filtered timetable.")
            continue
        identifier = draft.get("occurrenceId")
        expected = planned.get(identifier)
        fields = ("start", "end", "allDay", "memberOccurrences")
        if (draft.get("operation") != "create" or not expected or identifier in seen
                or draft.get("operationId") != identifier or draft.get("frequency")
                or any(draft.get(field) != expected.get(field) for field in fields)):
            raise RequestError("The reviewed timetable no longer matches the filtered occurrences. Rebuild the proposal.")
        if expected["calendar"].startswith("C") and (
                not destinations.get(expected["calendar"])
                or draft.get("calendarId") != destinations[expected["calendar"]]):
            raise RequestError("The destination no longer matches the filtered timetable. Rebuild the proposal.")
        if expected["calendar"].startswith("N"):
            index = int(expected["calendar"][1:]) - 1
            declared = projection["newCalendars"][index]
            if not any(item.get("operation") == "create-calendar" and item.get("calendarId") == draft.get("calendarId")
                       and (item.get("included") or item.get("saved")) and key(item.get("title", "")) == key(declared["name"])
                       for item in operations):
                raise RequestError("The new destination no longer matches the filtered timetable.")
        seen.add(identifier)
