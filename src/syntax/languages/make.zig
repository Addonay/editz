//! Make, and other files with recipes.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Make",
    .files = &.{ "Makefile", "makefile", ".mk", "Dockerfile", "Containerfile", "justfile", ".cmake", "CMakeLists.txt" },
    .line = &.{"#"},
    .sigils = "$",
    .ident = "-",
    .keywords = "include ifeq ifneq ifdef ifndef else endif define endef export FROM RUN COPY ADD CMD ENTRYPOINT " ++
        "ENV ARG WORKDIR EXPOSE VOLUME USER LABEL",
};
