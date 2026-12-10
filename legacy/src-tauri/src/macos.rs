//! macOS-only integration: the Finder service ("New neoDEX Tab Here"), Secure Keyboard
//! Entry, and making neoDEX the default app for `ssh://` links and shell scripts.
//! Everything is a no-op on other platforms.

// Until lib.rs wires these up.

use std::path::PathBuf;

/// Register neoDEX's services provider (Info.plist `NSServices`, message `newTabHere`):
/// Finder's "New neoDEX Tab Here" calls `handler` with the selected folders or files.
///
/// Must run on the main thread (call it from Tauri's `setup`). Call it once.
#[cfg(target_os = "macos")]
pub fn register_services(handler: impl Fn(Vec<PathBuf>) + Send + Sync + 'static) {
    use objc2::rc::Retained;
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSApplication, NSUpdateDynamicServices};

    if services::HANDLER.set(Box::new(handler)).is_err() {
        return; // already registered
    }
    let Some(mtm) = MainThreadMarker::new() else {
        eprintln!("macos: register_services must run on the main thread");
        return;
    };
    let provider: Retained<services::Provider> = services::Provider::new();
    let app = NSApplication::sharedApplication(mtm);
    // SAFETY: the provider implements the message Info.plist names.
    unsafe { app.setServicesProvider(Some(&provider)) };
    // The app holds the provider weakly in practice; keep it alive for the app's lifetime.
    std::mem::forget(provider);
    NSUpdateDynamicServices();
}

#[cfg(not(target_os = "macos"))]
pub fn register_services(_handler: impl Fn(Vec<PathBuf>) + Send + Sync + 'static) {}

#[cfg(target_os = "macos")]
mod services {
    use std::path::PathBuf;
    use std::sync::OnceLock;

    use objc2::rc::Retained;
    use objc2::runtime::{AnyObject, NSObject};
    use objc2::{define_class, msg_send, ClassType};
    #[allow(deprecated)] // the fallback for apps that still put a filenames list
    use objc2_app_kit::{NSFilenamesPboardType, NSPasteboard};
    use objc2_foundation::{NSArray, NSString, NSURL};

    pub(super) type Handler = Box<dyn Fn(Vec<PathBuf>) + Send + Sync>;
    pub(super) static HANDLER: OnceLock<Handler> = OnceLock::new();

    define_class!(
        #[unsafe(super(NSObject))]
        #[name = "NeoDEXServicesProvider"]
        pub(super) struct Provider;

        impl Provider {
            /// `- (void)newTabHere:(NSPasteboard *)pboard userData:(NSString *)data error:(NSString **)error`
            #[unsafe(method(newTabHere:userData:error:))]
            fn new_tab_here(&self, pboard: &NSPasteboard, _data: Option<&NSString>, _error: *mut *mut NSString) {
                let paths = paths_from(pboard);
                if let (false, Some(h)) = (paths.is_empty(), HANDLER.get()) {
                    h(paths);
                }
            }
        }
    );

    impl Provider {
        pub(super) fn new() -> Retained<Self> {
            // SAFETY: plain NSObject subclass with no ivars; `new` is alloc + init.
            unsafe { msg_send![Self::class(), new] }
        }
    }

    /// File URLs on the pasteboard, or the older filenames list.
    fn paths_from(pboard: &NSPasteboard) -> Vec<PathBuf> {
        let classes = NSArray::from_slice(&[NSURL::class()]);
        // SAFETY: the class array holds NSURL, which implements NSPasteboardReading.
        let urls = unsafe { pboard.readObjectsForClasses_options(&classes, None) };
        let mut out: Vec<PathBuf> = Vec::new();
        if let Some(urls) = urls {
            for i in 0..urls.count() {
                let obj: Retained<AnyObject> = urls.objectAtIndex(i);
                if let Ok(url) = obj.downcast::<NSURL>() {
                    if url.isFileURL() {
                        if let Some(p) = url.path() {
                            out.push(PathBuf::from(p.to_string()));
                        }
                    }
                }
            }
        }
        if out.is_empty() {
            // SAFETY: NSFilenamesPboardType is an immutable framework constant.
            #[allow(deprecated)]
            let list = pboard.propertyListForType(unsafe { NSFilenamesPboardType });
            if let Some(arr) = list.and_then(|l| l.downcast::<NSArray>().ok()) {
                for i in 0..arr.count() {
                    if let Ok(s) = arr.objectAtIndex(i).downcast::<NSString>() {
                        out.push(PathBuf::from(s.to_string()));
                    }
                }
            }
        }
        out
    }
}

// ── Secure Keyboard Entry ───────────────────────────────────────────────────────────

#[cfg(target_os = "macos")]
mod secure {
    use std::sync::Mutex;

    #[link(name = "Carbon", kind = "framework")]
    extern "C" {
        fn EnableSecureEventInput() -> i32;
        fn DisableSecureEventInput() -> i32;
    }

    /// Whether this process currently holds one Enable. The OS counts Enable/Disable calls,
    /// so they must stay balanced.
    static ON: Mutex<bool> = Mutex::new(false);

    pub fn set(on: bool) {
        let mut cur = ON.lock().unwrap();
        if *cur == on {
            return;
        }
        // SAFETY: Carbon calls with no arguments; balanced by the flag above.
        let status = unsafe { if on { EnableSecureEventInput() } else { DisableSecureEventInput() } };
        if status == 0 {
            *cur = on;
        } else {
            eprintln!("macos: secure event input {} failed: OSStatus {status}", if on { "enable" } else { "disable" });
        }
    }
}

/// Turn Secure Keyboard Entry on or off for this process (other apps then can't read the
/// keys typed into neoDEX). Repeated calls with the same value do nothing. Apple suggests
/// holding it only while the app is active: turn it off when the window loses focus.
#[cfg(target_os = "macos")]
pub fn set_secure_input(on: bool) {
    secure::set(on);
}

#[cfg(not(target_os = "macos"))]
pub fn set_secure_input(_on: bool) {}

// ── Default handler for ssh:// and shell scripts ────────────────────────────────────

#[cfg(target_os = "macos")]
mod launch_services {
    use std::ffi::c_void;

    use objc2::rc::Retained;
    use objc2_foundation::NSString;

    type CFStringRef = *const c_void;

    #[link(name = "CoreServices", kind = "framework")]
    extern "C" {
        fn LSSetDefaultHandlerForURLScheme(scheme: CFStringRef, bundle_id: CFStringRef) -> i32;
        fn LSSetDefaultRoleHandlerForContentType(content_type: CFStringRef, role: u32, bundle_id: CFStringRef) -> i32;
        fn LSCopyDefaultHandlerForURLScheme(scheme: CFStringRef) -> CFStringRef;
    }

    /// kLSRolesShell: the app that runs a document as a shell script.
    const LS_ROLES_SHELL: u32 = 0x0000_0008;
    /// UTIs of `.command` files and shell scripts.
    const SCRIPT_TYPES: [&str; 2] = ["com.apple.terminal.shell-script", "public.shell-script"];

    // NSString is toll-free bridged with CFString.
    fn cf(s: &NSString) -> CFStringRef {
        s as *const NSString as CFStringRef
    }

    pub fn make_default(bundle_id: &str) -> Result<(), String> {
        let id = NSString::from_str(bundle_id);
        let ssh = NSString::from_str("ssh");
        let mut errors = Vec::new();
        // SAFETY: valid CFStrings that outlive the calls.
        let status = unsafe { LSSetDefaultHandlerForURLScheme(cf(&ssh), cf(&id)) };
        if status != 0 {
            errors.push(format!("ssh:// links (OSStatus {status})"));
        }
        for uti in SCRIPT_TYPES {
            let t = NSString::from_str(uti);
            // SAFETY: as above.
            let status = unsafe { LSSetDefaultRoleHandlerForContentType(cf(&t), LS_ROLES_SHELL, cf(&id)) };
            if status != 0 {
                errors.push(format!("{uti} (OSStatus {status})"));
            }
        }
        if errors.is_empty() {
            Ok(())
        } else {
            Err(format!("couldn't become the default for {}", errors.join(", ")))
        }
    }

    pub fn ssh_handler() -> Option<String> {
        let ssh = NSString::from_str("ssh");
        // SAFETY: valid CFString; the result follows the Copy rule, so we own it.
        let r = unsafe { LSCopyDefaultHandlerForURLScheme(cf(&ssh)) };
        if r.is_null() {
            return None;
        }
        // SAFETY: a +1 CFString, bridged to NSString; Retained takes over that reference.
        let s: Retained<NSString> = unsafe { Retained::from_raw(r as *mut NSString) }?;
        Some(s.to_string())
    }
}

/// Make the app with `bundle_id` (neoDEX's own) the default for `ssh://` links and for
/// running `.command` files and shell scripts. macOS may ask the user to confirm.
#[cfg(target_os = "macos")]
pub fn make_default_terminal(bundle_id: &str) -> Result<(), String> {
    launch_services::make_default(bundle_id)
}

#[cfg(not(target_os = "macos"))]
pub fn make_default_terminal(_bundle_id: &str) -> Result<(), String> {
    Err("only available on macOS".into())
}

/// Bundle id of the app that opens `ssh://` links now, if any.
#[cfg(target_os = "macos")]
pub fn default_ssh_handler() -> Option<String> {
    launch_services::ssh_handler()
}

#[cfg(not(target_os = "macos"))]
pub fn default_ssh_handler() -> Option<String> {
    None
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;

    // Read-only checks; nothing here registers or changes system settings.
    #[test]
    fn queries_dont_crash() {
        if let Some(id) = default_ssh_handler() {
            assert!(!id.is_empty());
        }
    }
}
