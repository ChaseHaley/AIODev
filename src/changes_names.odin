package main

import "core:fmt"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// How the Agent changes panel names and dates agents (D-114): an agent is named by its newest turn title that
// is not an error, cleaned of Markdown, else by its open pane's title, its work tree or the files it changed
// most; a title that is an error is a warning, never a name. Times read as the panel says them ("now", "12m",
// "5h", "Fri", "Nov 17"), and agents group by when they last worked, in local days.

// The panel's caption of each agent group, by rank: working, open panes, today, yesterday, then the weekday
// (filled in per day), then older.
CHANGES_GROUP_WORKING :: 0
CHANGES_GROUP_OPEN :: 1
CHANGES_GROUP_TODAY :: 2
CHANGES_GROUP_OLDER :: 9

@(private = "file", rodata)
GROUP_CAPTIONS := [?]string{"Working", "Open panes", "Today", "Yesterday"}
@(private = "file")
OLDER_CAPTION :: "Last week and older"
@(private = "file", rodata)
WEEKDAYS := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
@(private = "file", rodata)
MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

// The warning a title gives when it is an error rather than a prompt: an API error body ("429 {…
// "type":"error"…}") or a usage limit; "" for any other title. In temporary memory.
@(require_results)
changes_title_error :: proc(title: string) -> string {
	if len(title) >= 5 && is_digit(title[0]) && is_digit(title[1]) && is_digit(title[2]) && title[3] == ' ' &&
	   title[4] == '{' && strings.contains(title, `"type":"error"`) {
		if strings.contains(title, "rate_limit_error") {return "Rate limited (429)"}
		return fmt.tprintf("API error %s", title[:3])
	}
	if contains_fold(title, "usage limit has been reached") {return "Usage limit reached"}
	return ""
}

@(private = "file")
is_digit :: proc(b: u8) -> bool {return b >= '0' && b <= '9'}

// Whether `s` holds `part`, ignoring ASCII case.
@(private = "file", require_results)
contains_fold :: proc(s, part: string) -> bool {
	if len(part) == 0 {return true}
	for i in 0 ..= len(s) - len(part) {
		if strings.equal_fold(s[i:i + len(part)], part) {return true}
	}
	return false
}

// A title as plain text: its first line, links as their text, file links as the file's name, without the
// `**`, `__` and backtick markers, its runs of whitespace one space and trimmed. In temporary memory.
@(require_results)
changes_title_clean :: proc(title: string) -> string {
	line := title
	if end := strings.index_any(line, "\r\n"); end >= 0 {line = line[:end]}
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(line); {
		if line[i] == '[' {
			if text, next, ok := link_at(line, i); ok {
				strings.write_string(&b, text)
				i = next
				continue
			}
		}
		strings.write_byte(&b, line[i])
		i += 1
	}
	linked := strings.to_string(b)
	b = strings.builder_make(context.temp_allocator)
	for i := 0; i < len(linked); {
		if strings.has_prefix(linked[i:], "file:///") {
			end := i
			for end < len(linked) && !is_space(linked[end]) {end += 1}
			path := linked[i + len("file:///"):end]
			if slash := strings.last_index_byte(path, '/'); slash >= 0 {
				name := path[slash + 1:]
				close := strings.index_byte(name, ')')
				if close != 0 && name != "" {
					if close > 0 {name = name[:close]}
					strings.write_string(&b, name)
					i += len("file:///") + slash + 1 + len(name)
					continue
				}
			}
		}
		strings.write_byte(&b, linked[i])
		i += 1
	}
	plain := strings.to_string(b)
	b = strings.builder_make(context.temp_allocator)
	space := false
	for i := 0; i < len(plain); {
		if strings.has_prefix(plain[i:], "**") || strings.has_prefix(plain[i:], "__") {
			i += 2
			continue
		}
		if plain[i] == '`' {
			i += 1
			continue
		}
		r, size := utf8.decode_rune_in_string(plain[i:])
		if unicode.is_space(r) {
			space = true
		} else {
			if space && strings.builder_len(b) > 0 {strings.write_byte(&b, ' ')}
			space = false
			strings.write_string(&b, plain[i:i + size])
		}
		i += size
	}
	return strings.to_string(b)
}

@(private = "file")
is_space :: proc(b: u8) -> bool {return b == ' ' || b == '\t' || b == '\r' || b == '\n'}

// A Markdown link `[text](url)` starting at `at`: its text and where the link ends.
@(private = "file", require_results)
link_at :: proc(s: string, at: int) -> (text: string, next: int, ok: bool) {
	close := strings.index_byte(s[at:], ']')
	if close < 0 {return}
	close += at
	if close + 1 >= len(s) || s[close + 1] != '(' {return}
	end := strings.index_byte(s[close + 2:], ')')
	if end < 0 {return}
	return s[at + 1:close], close + 2 + end + 1, true
}

// The folder name of a work tree, without the `<repository folder>-` its name starts with when it was made
// beside the main work tree `main` (`AIODev-pane-area-tabs` is `pane-area-tabs`).
@(require_results)
changes_worktree_name :: proc(worktree, main: string) -> string {
	name := folder_of(worktree)
	lead := folder_of(main)
	if lead == "" || len(name) <= len(lead) + 1 || name[len(lead)] != '-' {return name}
	if !strings.equal_fold(name[:len(lead)], lead) {return name}
	return name[len(lead) + 1:]
}

@(private = "file", require_results)
folder_of :: proc(path: string) -> string {
	trimmed := strings.trim_right(path, "/\\")
	cut := max(strings.last_index_byte(trimmed, '/'), strings.last_index_byte(trimmed, '\\'))
	return trimmed[cut + 1:]
}

// An agent's name before telling apart agents that share one: its title (cleaned, not an error), else its
// open pane's title unless that is only the program's name, else its work tree's name, else its two most
// changed files, else the program, else "Agent". In temporary memory.
@(require_results)
changes_agent_base_name :: proc(title, pane_title, program, worktree: string, files: []string) -> string {
	if title != "" {return title}
	if pane_title != "" && !strings.equal_fold(pane_title, program) {return pane_title}
	if worktree != "" {return worktree}
	switch {
	case len(files) >= 2 && files[0] != "" && files[1] != "":
		return fmt.tprintf("%s, %s", files[0], files[1])
	case len(files) >= 1 && files[0] != "":
		return files[0]
	case program != "":
		return program
	}
	return "Agent"
}

// Tells apart agents whose names are the same: each adds " · <file>" for a file among its most changed
// that no other agent of that name has. One with no such file keeps its name. The names are replaced in
// place, in temporary memory.
changes_agent_names_settle :: proc(names: []string, files: [][TURN_AGENT_FILES]string) {
	bases := make([]string, len(names), context.temp_allocator)
	copy(bases, names)
	for base, i in bases {
		shared := false
		for other, j in bases {
			if j != i && other == base {shared = true}
		}
		if !shared {continue}
		for file in files[i] {
			if file == "" {continue}
			unique := true
			for other, j in bases {
				if j == i || other != base {continue}
				for theirs in files[j] {
					if theirs == file {unique = false}
				}
			}
			if unique {
				names[i] = fmt.tprintf("%s \u00b7 %s", base, file)
				break
			}
		}
	}
}

// The local calendar day of a Unix-millisecond time, `offset` seconds east of UTC.
@(private = "file", require_results)
local_day :: proc(ms, offset: i64) -> i64 {
	seconds := ms / 1000 + offset
	if ms % 1000 < 0 {seconds -= 1}
	day := seconds / 86400
	if seconds % 86400 < 0 {day -= 1}
	return day
}

// How many local days before `now_ms` the day of `at_ms` is.
@(private = "file", require_results)
days_back :: proc(at_ms, now_ms, offset: i64) -> i64 {
	return local_day(now_ms, offset) - local_day(at_ms, offset)
}

// The weekday of a local day, 0 for Sunday: the first Unix day was a Thursday.
@(private = "file", require_results)
weekday_of :: proc(day: i64) -> int {
	return int(((day + 4) % 7 + 7) % 7)
}

// When an agent last worked, as the panel says it: "now" under a minute, "12m", "5h" under a day, the
// short weekday within the last seven local days, else the month and day ("Nov 17"). `offset` is the local
// time's seconds east of UTC. Written into `buf`.
@(require_results)
changes_ago :: proc(at_ms, now_ms, offset: i64, buf: []u8) -> string {
	minutes := max(0, now_ms - at_ms) / 60_000
	switch {
	case minutes < 1:
		return fmt.bprint(buf, "now")
	case minutes < 60:
		return fmt.bprintf(buf, "%dm", minutes)
	case minutes < 24 * 60:
		return fmt.bprintf(buf, "%dh", minutes / 60)
	}
	day := local_day(at_ms, offset)
	if days_back(at_ms, now_ms, offset) < 7 {return fmt.bprint(buf, WEEKDAYS[weekday_of(day)][:3])}
	_, month, date := civil_of(day)
	return fmt.bprintf(buf, "%s %d", MONTHS[month - 1], date)
}

// The calendar date of a day counted from 1970-01-01 (Howard Hinnant's civil_from_days).
@(private = "file", require_results)
civil_of :: proc(day: i64) -> (year, month, date: int) {
	z := day + 719468
	era := (z >= 0 ? z : z - 146096) / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	date = int(doy - (153 * mp + 2) / 5 + 1)
	month = int(mp < 10 ? mp + 3 : mp - 9)
	year = int(yoe + era * 400 + (month <= 2 ? 1 : 0))
	return
}

// The group the panel lists an agent under and its caption: working agents, then those with an open pane,
// then by the local day they last worked: today, yesterday, the weekday within the last seven days, older.
// The rank orders the groups.
@(require_results)
changes_agent_group :: proc(working, open: bool, at_ms, now_ms, offset: i64) -> (rank: int, caption: string) {
	switch {
	case working:
		return CHANGES_GROUP_WORKING, GROUP_CAPTIONS[CHANGES_GROUP_WORKING]
	case open:
		return CHANGES_GROUP_OPEN, GROUP_CAPTIONS[CHANGES_GROUP_OPEN]
	}
	back := max(0, days_back(at_ms, now_ms, offset))
	switch {
	case back < 2:
		return CHANGES_GROUP_TODAY + int(back), GROUP_CAPTIONS[CHANGES_GROUP_TODAY + int(back)]
	case back < 7:
		return CHANGES_GROUP_TODAY + int(back), WEEKDAYS[weekday_of(local_day(at_ms, offset))]
	}
	return CHANGES_GROUP_OLDER, OLDER_CAPTION
}
