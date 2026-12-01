package term

import "aio:resume"
import "core:log"
import "core:strings"
import "core:sync"

// The terminal side of the Program Resume Protocol (OSC 7577) that needs the token: each process the
// session starts gets a fresh token in OSC7577_TOKEN, and only reports whose mac proves they came
// from a holder of that token reach the app. The app decides what to keep (see program_resume.odin).

// Verified reports kept between app ticks; more are dropped until the app takes them.
@(private)
RESUME_REPORT_LIMIT :: 16

// Arms the session for the process spawn is about to start: a new token every start, so a report
// can never be verified with the token of an earlier process. The reader of any earlier process has
// been joined, so nothing reads the token while it changes.
@(private)
resume_arm :: proc(s: ^Session) {
	s.resume_token = resume.token_new()
	s.resume_armed = true
}

// Keeps an OSC 7577 body when its mac verifies with this process's token; any other body is ignored
// without effect, as the protocol requires. Called by the reader thread outside the session mutex.
@(private)
resume_report_keep :: proc(s: ^Session, body: []u8) {
	if !s.resume_armed || !resume.mac_valid(body, s.resume_token[:]) {return}
	text, clone_error := strings.clone(string(body), s.allocator)
	if clone_error != nil {return}
	sync.mutex_lock(&s.mutex)
	kept := false
	if len(s.resume_reports) < RESUME_REPORT_LIMIT {
		_, append_error := append(&s.resume_reports, text)
		kept = append_error == nil
	}
	sync.mutex_unlock(&s.mutex)
	if !kept {
		delete(text, s.allocator)
		log.warn("term: dropped a program resume report; too many arrived before the app read them")
		return
	}
	sync.atomic_store(&s.resume_ready, true)
}

// Transfers the verified OSC 7577 bodies the process reported since the last call, oldest first;
// destroy_resume_reports releases them.
take_resume_reports :: proc(s: ^Session) -> [dynamic]string {
	if !sync.atomic_load(&s.resume_ready) {return nil}
	sync.mutex_lock(&s.mutex)
	defer sync.mutex_unlock(&s.mutex)
	result := s.resume_reports
	s.resume_reports = make([dynamic]string, s.allocator)
	sync.atomic_store(&s.resume_ready, false)
	return result
}

destroy_resume_reports :: proc(list: [dynamic]string) {
	for item in list {delete(item, list.allocator)}
	delete(list)
}

// Drops the reports of a process that has stopped; the caller holds the session mutex unless no
// thread can still reach the session.
@(private)
resume_reports_drop :: proc(s: ^Session) {
	for item in s.resume_reports {delete(item, s.allocator)}
	clear(&s.resume_reports)
	sync.atomic_store(&s.resume_ready, false)
}
