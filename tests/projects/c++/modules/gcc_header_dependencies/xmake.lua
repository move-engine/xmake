set_languages("c++20")

target("header_deps")
    set_kind("binary")
    add_files("*.cpp", "*.mpp")
    add_includedirs("build")
