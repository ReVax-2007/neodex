//! neoDEX's session daemon: shells that outlive the app, workspaces of tabs, splits and
//! floating panes, layout files, and saved workspaces that can be brought back.
//! See native/README.md.

pub mod client;
pub mod layout;
pub mod paths;
pub mod procinfo;
pub mod proto;
pub mod server;
