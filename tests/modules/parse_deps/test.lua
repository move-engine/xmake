import("core.tools.gcc.parse_deps")

function test_dollar_in_path(t)
    local header = path.join(os.projectdir(), "a$b", "header.h")
    local escaped = path.unix(header):replace("$", "$$", {plain = true})
    local results = parse_deps("main.o: main.c " .. escaped .. "\n")
    t:require(table.contains(results, path.join("a$b", "header.h")))
end

function test_phony_rules(t)
    local results = parse_deps("main.o another-target: main.cpp last\\ header.h\r\nlast\\ header.h:\r\n")
    t:require(#results == 2)
    t:require(table.contains(results, "main.cpp"))
    t:require(table.contains(results, "last header.h"))
end
