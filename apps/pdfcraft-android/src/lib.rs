//! PdfCraft for Android phones and tablets (Galaxy A54, Galaxy Tab S9 FE and others, Android 8+).
//!
//! The desktop app itself, [`PdfCraftApp`] with every feature the desktop build has, in a
//! NativeActivity. What differs on Android:
//!
//! * Files: Android has no system file panel an app without Java can wait on, so craft-dialogs'
//!   own in-app chooser answers every Open, Save and Folder pick, over the device's shared storage
//!   (Download, Documents, …). The first start asks for "All files access" once.
//! * Open with: a PDF tapped in the file manager, the browser or a mail opens here (the manifest's
//!   VIEW filter; `CraftActivity` hands the file over as a path).
//! * Clipboard: copy and paste work inside PdfCraft; the system clipboard is not reached yet.
//! * Printing goes through the same print pipeline to a PDF file; there is no system printer list.
//! * The layout adapts to the phone or tablet ([`adaptive`]), and [`shell`] maps Back, the
//!   on-screen keyboard and the system bars.

#![deny(clippy::unwrap_used, clippy::expect_used, clippy::panic, clippy::unimplemented, clippy::todo, clippy::unreachable)]

/// The app's name, as its messages say it.
pub const APP_NAME: &str = "PdfCraft";

pub mod activity;
pub mod adaptive;
pub mod chooser;
pub mod crash;
pub mod gestures;
pub mod jvm;
pub mod shell;
pub mod storage;
pub mod system_picker;

use pdfcraft_ui_egui::PdfCraftApp;

pub const APP_ID: &str = "ai.storyteller.pdfcraft";

/// Installs the craft runtime (fonts, window host, system readers), as the desktop does, with the
/// system's own frame: on Android the screen is the window.
fn install_runtime(cc: &eframe::CreationContext<'_>, lang: pdfcraft_ui_egui::i18n::Lang) -> Result<(), String> {
    use craft::host::target::{Backend, ShellInfo};
    use craft::ui::InstallSpec;
    use craft::window::policy::{Backend as WindowBackend, TitleBarPref, decide_for};
    let ctx = cc.egui_ctx.clone();
    let system = craft::ui::runtime::env::SystemReader::start(move || ctx.request_repaint());
    let windows = std::sync::Arc::new(craft::window::system::SystemWindows);
    let frame = decide_for(craft::window::Prefix::new("PDFCRAFT"), WindowBackend::from_env(), TitleBarPref::System);
    let spec = InstallSpec::new(ShellInfo::default().backend(Backend::from_env()), windows).system(system).app_id(APP_ID).frame(frame);
    craft::ui::shell::embed::install(&cc.egui_ctx, spec, &pdfcraft_ui_egui::fonts::ui_fonts(lang))
        .map(drop)
        .map_err(|error| format!("the runtime could not be installed: {error}"))
}

/// The app, set up as the desktop's `app_creator` sets it up, minus what Android has no use for
/// (single instance, window placement, native menus, update checks, agent sockets).
/// Returns the app and the sender that queues files for it to open (as the desktop's "Open
/// with" and second-instance requests do).
pub fn create(cc: &eframe::CreationContext<'_>) -> Result<(PdfCraftApp, craft::platform::open::IntakeSender), String> {
    use pdfcraft_ui_egui::i18n::{AUTO, Lang, normalize_pref};
    let settings = pdfcraft_ui_egui::settings::open();
    let lang = Lang::from_pref(settings.get().behavior.language.as_deref().and_then(normalize_pref).unwrap_or(AUTO));
    install_runtime(cc, lang)?;
    let ctx = cc.egui_ctx.clone();
    let wake = craft::host::Wake::new(move || ctx.request_repaint());
    let (intake, opener) = craft::platform::open::FileIntake::new(wake);
    let mut app = PdfCraftApp::with_intake(&cc.egui_ctx, intake);
    app.units = pdfcraft_ui_egui::units::Unit::system();
    app.apply_settings(settings.get());
    app.attach_settings(settings);
    // Releases come from the APK on GitHub; there is no in-place update on Android.
    app.set_startup_update_check(false);
    app.ocr_verify.dictionary_dir = pdfcraft_ui_egui::settings::dictionary_dir();
    app.build_commit = option_env!("PDFCRAFT_BUILD_SHA").map(str::to_owned);
    app.build_date = option_env!("PDFCRAFT_BUILD_DATE").map(str::to_owned);
    app.build_version = Some(env!("CARGO_PKG_VERSION").to_owned());
    app.renderer = Some("OpenGL ES (glow)".to_owned());
    Ok((app, opener))
}

#[cfg(target_os = "android")]
mod android {
    use winit::platform::android::activity::AndroidApp;

    struct Activity(AndroidApp);

    impl super::shell::Platform for Activity {
        fn content_rect(&self) -> Option<[i32; 4]> {
            let r = self.0.content_rect();
            Some([r.left, r.top, r.right, r.bottom])
        }
        fn soft_keyboard(&self, show: bool) {
            if show { self.0.show_soft_input(true) } else { self.0.hide_soft_input(true) }
        }
    }

    /// The entry point NativeActivity calls (`android.app.lib_name` in the manifest).
    #[allow(unsafe_code)]
    #[unsafe(no_mangle)]
    fn android_main(app: AndroidApp) {
        // The activity itself (ndk_context only has the application): every Java call needs it.
        crate::jvm::set(app.vm_as_ptr(), app.activity_as_ptr());
        android_logger::init_once(android_logger::Config::default().with_max_level(log::LevelFilter::Info).with_tag("PdfCraft"));
        // A crash leaves a line in the log and in Android/data/<app id>/files/crash.txt.
        crate::crash::install(app.external_data_path());
        // Settings, recovery and caches go in the app's private storage; HOME is the shared
        // storage, so the file chooser starts where the person's PDFs are (Download, Documents).
        set_folders(app.internal_data_path().as_deref());
        // Open, Save and Folder show Android's own file picker (CraftActivity).
        craft::dialogs::set_android_picker(Box::new(|kind, extensions, name| {
            use crate::system_picker::Kind;
            use craft::dialogs::AndroidPick;
            let kind = match kind {
                AndroidPick::File => Kind::File,
                AndroidPick::Files => Kind::Files,
                AndroidPick::Folder => Kind::Folder,
                AndroidPick::Save => Kind::Save,
            };
            crate::system_picker::pick(kind, &extensions, name.as_deref())
        }));
        let options = eframe::NativeOptions {
            android_app: Some(app.clone()),
            renderer: eframe::Renderer::Glow,
            persistence_path: app.internal_data_path().map(|d| d.join("pdfcraft-window.ron")),
            ..Default::default()
        };
        let result = eframe::run_native(
            "PdfCraft",
            options,
            Box::new(move |cc| {
                let (pdf, opener) = super::create(cc)?;
                let mut shell = super::shell::AndroidShell::new(pdf, Box::new(Activity(app)));
                // A PDF opened from the file manager, the browser or a mail ("Open with PdfCraft").
                shell.on_open = Some(Box::new(move |paths| opener.open(paths)));
                // The emulator test runs the app's own File › Open, so the whole path is tested.
                shell.on_test = Some(Box::new(|pdf, ctx| {
                    log::info!("TEST: running file.open");
                    pdf.run_command(ctx, "file.open");
                }));
                Ok(Box::new(shell))
            }),
        );
        if let Err(e) = result {
            log::error!("PdfCraft stopped: {e}");
        }
        // Android may start the activity again in this same process, and winit's event loop can
        // be made only once: leave, so the next start is a fresh process. Settings and
        // documents were saved by on_exit above.
        std::process::exit(0);
    }

    /// Android sets neither HOME nor the XDG folders that the settings, recovery and cache
    /// folders are found from.
    fn set_folders(private: Option<&std::path::Path>) {
        // HOME too is private: recovery, autosave and whatever else the app keeps under it must be
        // writable with no permission. Files are reached through Android's picker, not by path.
        let mut vars = Vec::new();
        if let Some(private) = private {
            vars.extend([
                ("HOME", private.to_path_buf()),
                ("XDG_DATA_HOME", private.join("data")),
                ("XDG_CONFIG_HOME", private.join("config")),
                ("XDG_CACHE_HOME", private.join("cache")),
            ]);
        }
        for (key, path) in vars {
            let _ = std::fs::create_dir_all(&path);
            // Edition 2024 makes set_var unsafe: another thread could read the environment at
            // the same moment.
            #[allow(unsafe_code)]
            // SAFETY: android_main runs this before eframe or PdfCraft start any thread.
            unsafe {
                std::env::set_var(key, path);
            }
        }
    }
}
