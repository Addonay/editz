//! SQL.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "SQL",
    .files = &.{".sql"},
    .line = &.{"--"},
    .open = "/*",
    .close = "*/",
    .keywords = "select from where insert into values update set delete create table index view drop alter add " ++
        "primary key foreign references join left right inner outer on group by order having limit " ++
        "offset as and or not in is distinct union all case when then else end begin commit rollback " ++
        "SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD " ++
        "PRIMARY KEY FOREIGN REFERENCES JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT " ++
        "OFFSET AS AND OR NOT IN IS DISTINCT UNION ALL CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK",
    .constants = "true false null NULL TRUE FALSE",
};
