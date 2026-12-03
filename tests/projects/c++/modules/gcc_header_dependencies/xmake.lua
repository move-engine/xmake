set_languages("c++20")

target("header_deps")
    set_kind("binary")
    add_files("main.cpp", "detail.mpp")
    add_files("value.mpp", {force = {cxxflags = {"-MD", "-MP", "-MFbuild/user.d", "-MTuser-target", "-MQquoted-target"}}})
    add_includedirs("build")
