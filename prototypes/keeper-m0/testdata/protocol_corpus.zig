// Four choice bytes per example. They select documented cases in the model.
// I lengths use the low 13 bits of the final two bytes, plus one.
pub const frames: []const []const u8 = &.{
    "\x00\x00\x00\x00", // J, ordinary grant
    "\x04\x07\x00\x00", // J, notifying grant split across four writes
    "\x01\x02\x00\x00", // S, ordinary snapshot
    "\x05\x04\x00\x00", // S, change watch
    "\x02\x01\x00\x00", // I, one byte
    "\x02\x07\x1f\xff", // I, 8192 bytes
    "\x03\x03\x00\x00", // Z, size grant
};

pub const statuses: []const []const u8 = &.{
    "\x00\x00\x00\x00", // idle, BEL
    "\x01\x01\x11\x01", // working, ST
    "\x02\x00\x64\x02", // blocked, BEL
    "\x03\x01\x00\x03", // done, ST
    "\x04\x00\x00\xff", // error, BEL
};
