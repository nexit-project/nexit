// What the tests share: every check prints a line, and the program fails when
// one of them did.
#pragma once

#include <cstdio>
#include <format>
#include <string>

namespace check {

inline int failures = 0;

template <typename... Args>
bool that(bool ok, std::format_string<Args...> what, Args &&...args) {
	const std::string text = std::format(what, std::forward<Args>(args)...);
	std::printf("%s - %s\n", ok ? "ok" : "not ok", text.c_str());
	std::fflush(stdout);
	if (!ok) ++failures;
	return ok;
}

inline int result() { return failures ? 1 : 0; }

} // namespace check
