#!/usr/bin/env python3
r"""
Apply custom RustDesk modifications cleanly and idempotently.

Included patches (keeping all security/anti-brute-force D1/D2 & B3 protections intact,
and preserving official update check):
  1. [B1] Remove Android 12s ScamWarningDialog when starting screen sharing service.
  2. [B2] Simplify Android service startup dialogs (skip forced log-folder / file-transfer
          wizard & redundant pre-start confirmation dialog; keep OS permission prompts).
  3. [E2] Unlock `hide_cm` (Hide connection management window) for self-hosted OSS servers
          on Desktop (both Rust IPC backend and Flutter Settings UI).
  4. [P1] Windows auto-privacy mode on interactive remote sessions (once desktop is unlocked:
          blacks out physical monitors via WDA_EXCLUDEFROMCAPTURE and blocks local keyboard/mouse;
          manual toolbar toggle overrides cleanly; respects host `Enable privacy mode` permission).
  5. [P2] Default-enable `lock_after_session_end` on both host & controller UI, and enforce
          zero-flash disconnect order (lock Windows workstation BEFORE lifting privacy curtain).
  6. [P3] Android auto-lock on session end via AccessibilityService `GLOBAL_ACTION_LOCK_SCREEN`
          (Android 9+ / API 28+) and expose the toolbar toggle for Android peers.
  7. [P4] Android Shizuku true physical screen-off (`DisplayPowerUserService` via AIDL calling
          `DisplayControl`/`SurfaceControl.setDisplayPowerMode(0)` across Android 9-15+) with
          automatic zero-permission ultra-dim backlight fallback (`0.004f`) + in-app Shizuku tile.
  8. [P5] Windows Desktop integrated USB Android privacy console (`scrcpy -Sw --power-off-on-close`,
          multi-device `-s` selector, active RustDesk/scrcpy conflict guard, Mainland China mirror
          auto-failover with SHA-256 verification, 1-click ADB `PROJECT_MEDIA` grant, Shizuku
          activator, and masked ADB KeyEvent blind password/PIN unlock for lock & payment screens).
  9. [P6] Windows installer & uninstaller automatic UAC elevation (`ShellExecuteW("runas")`) before
          staging into `C:\Windows\Temp`, eliminating `0xD0000022` access-denied installation failures.
 10. [P7] Android Shizuku hardware-level keyboard mapping (`DisplayPowerUserService.injectKeyEvent`
          via `InputManagerGlobal`/`InputManager.injectInputEvent` as UID 2000 + numpad normalization),
          fixing PC keyboard & numpad input on Android 13-15 lock screen PIN pads, Alipay/WeChat/bank
          FLAG_SECURE payment screens, and apps without an Accessibility InputConnection.
 11. [P8] Zero-ADB blind-operation screenshot overlay & positioning box (`BlindOverlayLayer` in both
          Desktop & Mobile remote sessions): upload a local reference screenshot (lock screen / payment
          keypad), auto-align 1:1 to live `CanvasModel` display bounds with draggable/4-corner-resizable
          positioning frame + 3x4 keypad grid + opacity slider + saved presets, then lock into 100%
          click-through `IgnorePointer` mode so taps pass straight to the black remote screen even when
          ADB and Shizuku are both unavailable.
"""

import argparse
import os
import shutil
import sys


def install_file(root: str, custom_dir: str, rel_path: str, name: str) -> None:
    src = os.path.join(custom_dir, "files", rel_path)
    dst = os.path.join(root, rel_path)
    if not os.path.isfile(src):
        raise RuntimeError(f"[{name}] Missing bundled custom file: {src}")

    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(src, "rb") as f:
        src_bytes = f.read()

    if os.path.isfile(dst):
        with open(dst, "rb") as f:
            if f.read() == src_bytes:
                print(f"[OK] {name} ({rel_path}): already installed")
                return

    shutil.copyfile(src, dst)
    print(f"[INSTALLED] {name} ({rel_path})")


def patch_file(root: str, rel_path: str, name: str, old: str, new: str) -> None:
    full_path = os.path.join(root, rel_path)
    if not os.path.isfile(full_path):
        raise RuntimeError(f"[{name}] Missing target file: {rel_path}")

    with open(full_path, "rb") as f:
        raw = f.read()

    eol = "\r\n" if b"\r\n" in raw else "\n"
    text = raw.decode("utf-8").replace("\r\n", "\n")

    if new in text:
        print(f"[OK] {name} ({rel_path}): already applied")
        return

    count = text.count(old)
    if count != 1:
        raise RuntimeError(
            f"[FAIL] {name} ({rel_path}): expected 1 match for target snippet, found {count}"
        )

    updated = text.replace(old, new, 1)
    if eol == "\r\n":
        updated = updated.replace("\n", "\r\n")

    with open(full_path, "wb") as f:
        f.write(updated.encode("utf-8"))

    print(f"[APPLIED] {name} ({rel_path})")


def main() -> int:
    parser = argparse.ArgumentParser(description="Apply custom RustDesk patches.")
    parser.add_argument(
        "--root",
        default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        help="Path to RustDesk repository root",
    )
    parser.add_argument(
        "--allow-https-21114",
        action="store_true",
        help="Optional [E4]: keep :21114 port on https:// API Server URLs",
    )
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    custom_dir = os.path.dirname(os.path.abspath(__file__))
    print(f"Applying custom patches to: {root}")

    # 0. Install bundled custom source files (for both fork_master and upstream_release sync)
    install_file(
        root,
        custom_dir,
        "flutter/lib/desktop/widgets/scrcpy_usb_dialog.dart",
        "P5-file-scrcpy-dialog",
    )
    install_file(
        root,
        custom_dir,
        "flutter/android/app/src/main/aidl/com/carriez/flutter_hbb/IDisplayPowerService.aidl",
        "P4-file-shizuku-aidl",
    )
    install_file(
        root,
        custom_dir,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/DisplayPowerUserService.kt",
        "P4-file-shizuku-user-service",
    )
    install_file(
        root,
        custom_dir,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/AndroidPrivacyHelper.kt",
        "P4-file-android-privacy-helper",
    )
    install_file(
        root,
        custom_dir,
        "flutter/lib/common/widgets/blind_overlay.dart",
        "P8-file-blind-overlay",
    )

    # 1a. [B1] Android Start service button: bypass 12s ScamWarningDialog
    patch_file(
        root,
        "flutter/lib/mobile/pages/server_page.dart",
        "B1-start-button",
        """            ElevatedButton.icon(
                icon: const Icon(Icons.play_arrow),
                onPressed: () {
                  if (gFFI.userModel.userName.value.isEmpty &&
                      bind.mainGetLocalOption(key: "show-scam-warning") !=
                          "N") {
                    showScamWarning(context, serverModel);
                  } else {
                    serverModel.toggleService();
                  }
                },
                label: Text(translate("Start service")))""",
        """            ElevatedButton.icon(
                icon: const Icon(Icons.play_arrow),
                onPressed: () {
                  serverModel.toggleService();
                },
                label: Text(translate("Start service")))""",
    )

    # 1b. [B1] Android Screen Capture switch: bypass 12s ScamWarningDialog
    patch_file(
        root,
        "flutter/lib/mobile/pages/server_page.dart",
        "B1-screen-capture-switch",
        """          if (!hideStopService || !serverModel.mediaOk)
            PermissionRow(
                translate("Screen Capture"),
                serverModel.mediaOk,
                !serverModel.mediaOk &&
                        gFFI.userModel.userName.value.isEmpty &&
                        bind.mainGetLocalOption(key: "show-scam-warning") != "N"
                    ? () => showScamWarning(context, serverModel)
                    : serverModel.toggleService),""",
        """          if (!hideStopService || !serverModel.mediaOk)
            PermissionRow(
                translate("Screen Capture"),
                serverModel.mediaOk,
                serverModel.toggleService),""",
    )

    # 2. [B2] Simplify Android toggleService startup dialogs
    patch_file(
        root,
        "flutter/lib/models/server_model.dart",
        "B2-simplify-android-start",
        """    } else {
      if (isAndroid) {
        try {
          await AndroidDocuments.requireLogFolder();
          await showAndroidFileTransferSetup(gFFI);
        } catch (_) {
          debugPrint('Folder setup failed; continuing service startup');
        }
      }
      await checkRequestNotificationPermission();
      if (bind.mainGetLocalOption(key: kOptionDisableFloatingWindow) != 'Y') {
        await checkFloatingWindowPermission();
      }
      final res = await parent.target?.dialogManager
          .show<bool>((setState, close, context) {
        submit() => close(true);
        return CustomAlertDialog(
          title: Row(children: [
            const Icon(Icons.warning_amber_sharp,
                color: Colors.redAccent, size: 28),
            const SizedBox(width: 10),
            Text(translate("Warning")),
          ]),
          content: Text(translate("android_service_will_start_tip")),
          actions: [
            dialogButton("Cancel", onPressed: close, isOutline: true),
            dialogButton("OK", onPressed: submit),
          ],
          onSubmit: submit,
          onCancel: close,
        );
      });
      if (res == true) {
        startService();
      }
    }""",
        """    } else {
      await checkRequestNotificationPermission();
      if (bind.mainGetLocalOption(key: kOptionDisableFloatingWindow) != 'Y') {
        await checkFloatingWindowPermission();
      }
      startService();
    }""",
    )

    # 3a. [E2] Unlock hide_cm in Rust IPC (no Pro/custom-client gate)
    patch_file(
        root,
        "src/ipc.rs",
        "E2-unlock-hide-cm-ipc",
        """                } else if name == "hide_cm" {
                    value = if crate::hbbs_http::sync::is_pro() || crate::common::is_custom_client()
                    {
                        Some(hbb_common::password_security::hide_cm().to_string())
                    } else {
                        None
                    };""",
        """                } else if name == "hide_cm" {
                    value = Some(hbb_common::password_security::hide_cm().to_string());""",
    )

    # 3b. [E2] Expose hide_cm checkbox in Desktop Settings -> Security
    patch_file(
        root,
        "flutter/lib/desktop/pages/desktop_setting_page.dart",
        "E2-enable-hide-cm-ui",
        """            // if (usePassword)
            //   hide_cm(!locked).marginOnly(left: _kContentHSubMargin - 6),""",
        """            if (usePassword)
              hide_cm(!locked).marginOnly(left: _kContentHSubMargin - 6),""",
    )

    # 3c. [E2] Keep ServerModel.hideCm synced with allow-hide-cm option on Desktop
    patch_file(
        root,
        "flutter/lib/models/server_model.dart",
        "E2-sync-hide-cm-read",
        """    /*
    var hideCm = option2bool(
        'allow-hide-cm', await bind.mainGetOption(key: 'allow-hide-cm'));
    if (!(approveMode == 'password' &&
        verificationMethod == kUsePermanentPassword)) {
      hideCm = false;
    }
    */""",
        """    var nextHideCm = isDesktop
        ? option2bool(
            'allow-hide-cm', await bind.mainGetOption(key: 'allow-hide-cm'))
        : false;
    if (!(approveMode == 'password' &&
        verificationMethod == kUsePermanentPassword)) {
      nextHideCm = false;
    }""",
    )

    patch_file(
        root,
        "flutter/lib/models/server_model.dart",
        "E2-sync-hide-cm-apply",
        """    /*
    if (_hideCm != hideCm) {
      _hideCm = hideCm;
      if (desktopType == DesktopType.cm) {
        if (hideCm) {
          await hideCmWindow();
        } else {
          await showCmWindow();
        }
      }
      update = true;
    }
    */""",
        """    if (isDesktop && hideCm != nextHideCm) {
      hideCm = nextHideCm;
      if (desktopType == DesktopType.cm) {
        if (hideCm) {
          await hideCmWindow();
        } else {
          await showCmWindow();
        }
      }
      update = true;
    }""",
    )

    # 4a. [P1+P2] Connection struct: add Windows auto_privacy_pending, retry counter & settle timers
    patch_file(
        root,
        "src/server/connection.rs",
        "P1-connection-field",
        """    #[cfg(windows)]
    privacy_preparation: Option<(
        String,
        hbb_common::tokio::sync::oneshot::Receiver<ResultType<Option<u32>>>,
    )>,
    control_permissions: Option<ControlPermissions>,""",
        """    #[cfg(windows)]
    privacy_preparation: Option<(
        String,
        hbb_common::tokio::sync::oneshot::Receiver<ResultType<Option<u32>>>,
    )>,
    #[cfg(windows)]
    auto_privacy_pending: bool,
    #[cfg(windows)]
    auto_privacy_attempts: u8,
    #[cfg(windows)]
    auto_privacy_unlocked_at: Option<Instant>,
    #[cfg(windows)]
    auto_privacy_next_retry: Option<Instant>,
    control_permissions: Option<ControlPermissions>,""",
    )

    # 4b. [P1+P2] Connection::start init: enable auto_privacy_pending & default lock_after_session_end=true
    patch_file(
        root,
        "src/server/connection.rs",
        "P1P2-connection-init",
        """            #[cfg(windows)]
            privacy_preparation: None,
            control_permissions,
            last_test_delay: None,
            network_delay: 0,
            lock_after_session_end: false,""",
        """            #[cfg(windows)]
            privacy_preparation: None,
            #[cfg(windows)]
            auto_privacy_pending: true,
            #[cfg(windows)]
            auto_privacy_attempts: 0,
            #[cfg(windows)]
            auto_privacy_unlocked_at: None,
            #[cfg(windows)]
            auto_privacy_next_retry: None,
            control_permissions,
            last_test_delay: None,
            network_delay: 0,
            lock_after_session_end: true,""",
    )

    # 4c. [P1] Auto-activate Windows Privacy Mode once interactive desktop settles (1.2s grace + silent retries on attempts 1-2)
    patch_file(
        root,
        "src/server/connection.rs",
        "P1-auto-privacy-tick",
        """                    #[cfg(windows)]
                    if let Some((impl_key, _)) = conn.privacy_preparation.as_ref() {
                        let impl_key = impl_key.clone();
                        conn.turn_on_privacy(impl_key).await;
                    }""",
        """                    #[cfg(windows)]
                    if let Some((impl_key, _)) = conn.privacy_preparation.as_ref() {
                        let impl_key = impl_key.clone();
                        conn.turn_on_privacy(impl_key).await;
                    }
                    #[cfg(windows)]
                    if conn.auto_privacy_pending
                        && conn.privacy_preparation.is_none()
                        && conn.is_authed_remote_conn()
                        && conn.keyboard
                        && !conn.disable_keyboard
                        && conn.privacy_mode
                        && privacy_mode::is_privacy_mode_supported()
                    {
                        if crate::platform::windows::is_logon_screen() {
                            conn.auto_privacy_unlocked_at = None;
                        } else if privacy_mode::is_in_privacy_mode() {
                            conn.auto_privacy_pending = false;
                        } else {
                            let unlocked_at = *conn
                                .auto_privacy_unlocked_at
                                .get_or_insert_with(Instant::now);
                            let settle_ok = unlocked_at.elapsed()
                                >= std::time::Duration::from_millis(1200);
                            let retry_ok = conn
                                .auto_privacy_next_retry
                                .map_or(true, |t| Instant::now() >= t);
                            if settle_ok && retry_ok {
                                if conn.auto_privacy_attempts < 3 {
                                    conn.auto_privacy_attempts += 1;
                                    let impl_key = privacy_mode::get_cur_impl_key()
                                        .unwrap_or_else(|| {
                                            privacy_mode::DEFAULT_PRIVACY_MODE_IMPL.clone()
                                        });
                                    // Suppress transient error popups on attempts 1-2 while the
                                    // broker window resets across unlock or display wake.
                                    let suppress_err = conn.auto_privacy_attempts < 3;
                                    conn.turn_on_privacy_inner(impl_key, suppress_err).await;
                                    if privacy_mode::is_in_privacy_mode()
                                        || conn.auto_privacy_attempts >= 3
                                    {
                                        conn.auto_privacy_pending = false;
                                    } else {
                                        conn.auto_privacy_next_retry = Some(
                                            Instant::now()
                                                + std::time::Duration::from_millis(1500),
                                        );
                                    }
                                } else {
                                    conn.auto_privacy_pending = false;
                                }
                            }
                        }
                    }""",
    )

    # 4d. [P1+P4] Manual toolbar privacy toggle overrides auto_privacy_pending & controls Android screen-off directly
    patch_file(
        root,
        "src/server/connection.rs",
        "P1-manual-toggle-override",
        """    async fn toggle_privacy_mode(&mut self, t: TogglePrivacyMode) {
        if t.on {
            self.turn_on_privacy(t.impl_key).await;
        } else {
            self.turn_off_privacy(t.impl_key).await;
        }
    }""",
        """    async fn toggle_privacy_mode(&mut self, t: TogglePrivacyMode) {
        #[cfg(windows)]
        {
            self.auto_privacy_pending = false;
        }
        #[cfg(target_os = "android")]
        {
            self.android_privacy_pending = false;
            let conn_id = self.inner.id().to_string();
            let impl_key = if t.impl_key.is_empty() {
                "privacy_mode_impl_mag".to_owned()
            } else {
                t.impl_key
            };
            if t.on {
                let _ = scrap::android::call_main_service_set_by_name(
                    "privacy_on",
                    Some(&conn_id),
                    None,
                );
                self.send(crate::common::make_privacy_mode_msg(
                    back_notification::PrivacyModeState::PrvOnSucceeded,
                    impl_key,
                ))
                .await;
            } else {
                let _ = scrap::android::call_main_service_set_by_name(
                    "privacy_off",
                    None,
                    Some(&conn_id),
                );
                self.send(crate::common::make_privacy_mode_msg(
                    back_notification::PrivacyModeState::PrvOffSucceeded,
                    impl_key,
                ))
                .await;
            }
            return;
        }
        #[cfg(not(target_os = "android"))]
        if t.on {
            self.turn_on_privacy(t.impl_key).await;
        } else {
            self.turn_off_privacy(t.impl_key).await;
        }
    }""",
    )

    # 4e. [P1] Add silent-retry error suppression in turn_on_privacy_inner for transient Windows unlock races
    patch_file(
        root,
        "src/server/connection.rs",
        "P1-turn-on-privacy-silent-retry",
        """    async fn turn_on_privacy(&mut self, impl_key: String) {
        if !self.is_authed_remote_conn() || !self.privacy_mode {
            #[cfg(windows)]
            self.privacy_preparation.take();
            let msg_out = crate::common::make_privacy_mode_msg(
                back_notification::PrivacyModeState::PrvOnFailedDenied,
                impl_key,
            );
            self.send(msg_out).await;
            return;
        }

        #[cfg(windows)]
        let prepared_display = match self.poll_privacy_preparation(&impl_key) {
            Ok(std::task::Poll::Pending) => return,
            Ok(std::task::Poll::Ready(display)) => display,
            Err(error) => {
                const LOG_INTERVAL: Duration = Duration::from_secs(1);
                hbb_common::throttled_log!(
                    LOG_INTERVAL,
                    error,
                    "Failed to prepare privacy mode: {}",
                    error
                );
                self.send(crate::common::make_privacy_mode_msg_with_details(
                    back_notification::PrivacyModeState::PrvOnFailed,
                    error.to_string(),
                    impl_key,
                ))
                .await;
                return;
            }
        };

        let msg_out = if !privacy_mode::is_privacy_mode_supported() {
            crate::common::make_privacy_mode_msg_with_details(
                back_notification::PrivacyModeState::PrvNotSupported,
                "Unsupported. 1 Multi-screen is not supported. 2 Please confirm the license is activated.".to_string(),
                impl_key,
            )
        } else {
            let is_pre_privacy_on = privacy_mode::is_in_privacy_mode();
            let pre_impl_key = privacy_mode::get_cur_impl_key();

            if is_pre_privacy_on {
                if let Some(pre_impl_key) = pre_impl_key {
                    if !privacy_mode::is_current_privacy_mode_impl(&pre_impl_key) {
                        let off_msg = crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOffSucceeded,
                            pre_impl_key,
                        );
                        self.send(off_msg).await;
                    }
                }
            }

            let turn_on_res = privacy_mode::turn_on_privacy(
                &impl_key,
                self.inner.id,
                #[cfg(windows)]
                prepared_display,
            )
            .await;
            match turn_on_res {
                Some(Ok(res)) => {
                    if res {
                        let err_msg = privacy_mode::check_privacy_mode_err(
                            self.inner.id,
                            self.display_idx,
                            5_000,
                        );
                        if err_msg.is_empty() {
                            privacy_mode::close_other_remote_connections_for_privacy(self.inner.id);
                            crate::common::make_privacy_mode_msg(
                                back_notification::PrivacyModeState::PrvOnSucceeded,
                                impl_key,
                            )
                        } else {
                            log::error!(
                                "Check privacy mode failed: {}, turn off privacy mode.",
                                &err_msg
                            );
                            let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                            crate::common::make_privacy_mode_msg_with_details(
                                back_notification::PrivacyModeState::PrvOnFailed,
                                err_msg,
                                impl_key,
                            )
                        }
                    } else {
                        crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOnFailed,
                            impl_key,
                        )
                    }
                }
                Some(Err(e)) => {
                    log::error!("Failed to turn on privacy mode. {}", e);
                    if privacy_mode::is_in_privacy_mode() {
                        // Use this connection's ID so a failed request cannot disable another
                        // connection's privacy mode: INVALID_PRIVACY_MODE_CONN_ID would bypass
                        // the ownership check (see `check_off_conn_id`).
                        let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                    }
                    crate::common::make_privacy_mode_msg_with_details(
                        back_notification::PrivacyModeState::PrvOnFailed,
                        e.to_string(),
                        impl_key,
                    )
                }
                None => crate::common::make_privacy_mode_msg_with_details(
                    back_notification::PrivacyModeState::PrvOffFailed,
                    "Not supported".to_string(),
                    impl_key,
                ),
            }
        };
        self.send(msg_out).await;
    }""",
        """    async fn turn_on_privacy(&mut self, impl_key: String) {
        self.turn_on_privacy_inner(impl_key, false).await;
    }

    async fn turn_on_privacy_inner(&mut self, impl_key: String, suppress_error: bool) {
        if !self.is_authed_remote_conn() || !self.privacy_mode {
            #[cfg(windows)]
            self.privacy_preparation.take();
            if !suppress_error {
                let msg_out = crate::common::make_privacy_mode_msg(
                    back_notification::PrivacyModeState::PrvOnFailedDenied,
                    impl_key,
                );
                self.send(msg_out).await;
            }
            return;
        }

        #[cfg(windows)]
        let prepared_display = match self.poll_privacy_preparation(&impl_key) {
            Ok(std::task::Poll::Pending) => return,
            Ok(std::task::Poll::Ready(display)) => display,
            Err(error) => {
                const LOG_INTERVAL: Duration = Duration::from_secs(1);
                hbb_common::throttled_log!(
                    LOG_INTERVAL,
                    error,
                    "Failed to prepare privacy mode: {}",
                    error
                );
                if !suppress_error {
                    self.send(crate::common::make_privacy_mode_msg_with_details(
                        back_notification::PrivacyModeState::PrvOnFailed,
                        error.to_string(),
                        impl_key,
                    ))
                    .await;
                }
                return;
            }
        };

        let mut is_error = false;
        let msg_out = if !privacy_mode::is_privacy_mode_supported() {
            is_error = true;
            crate::common::make_privacy_mode_msg_with_details(
                back_notification::PrivacyModeState::PrvNotSupported,
                "Unsupported. 1 Multi-screen is not supported. 2 Please confirm the license is activated.".to_string(),
                impl_key,
            )
        } else {
            let is_pre_privacy_on = privacy_mode::is_in_privacy_mode();
            let pre_impl_key = privacy_mode::get_cur_impl_key();

            if is_pre_privacy_on {
                if let Some(pre_impl_key) = pre_impl_key {
                    if !privacy_mode::is_current_privacy_mode_impl(&pre_impl_key) {
                        let off_msg = crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOffSucceeded,
                            pre_impl_key,
                        );
                        self.send(off_msg).await;
                    }
                }
            }

            let turn_on_res = privacy_mode::turn_on_privacy(
                &impl_key,
                self.inner.id,
                #[cfg(windows)]
                prepared_display,
            )
            .await;
            match turn_on_res {
                Some(Ok(res)) => {
                    if res {
                        let err_msg = privacy_mode::check_privacy_mode_err(
                            self.inner.id,
                            self.display_idx,
                            5_000,
                        );
                        if err_msg.is_empty() {
                            privacy_mode::close_other_remote_connections_for_privacy(self.inner.id);
                            crate::common::make_privacy_mode_msg(
                                back_notification::PrivacyModeState::PrvOnSucceeded,
                                impl_key,
                            )
                        } else {
                            is_error = true;
                            log::error!(
                                "Check privacy mode failed: {}, turn off privacy mode.",
                                &err_msg
                            );
                            let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                            crate::common::make_privacy_mode_msg_with_details(
                                back_notification::PrivacyModeState::PrvOnFailed,
                                err_msg,
                                impl_key,
                            )
                        }
                    } else {
                        is_error = true;
                        crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOnFailed,
                            impl_key,
                        )
                    }
                }
                Some(Err(e)) => {
                    is_error = true;
                    log::error!("Failed to turn on privacy mode. {}", e);
                    if privacy_mode::is_in_privacy_mode() {
                        // Use this connection's ID so a failed request cannot disable another
                        // connection's privacy mode: INVALID_PRIVACY_MODE_CONN_ID would bypass
                        // the ownership check (see `check_off_conn_id`).
                        let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                    }
                    crate::common::make_privacy_mode_msg_with_details(
                        back_notification::PrivacyModeState::PrvOnFailed,
                        e.to_string(),
                        impl_key,
                    )
                }
                None => {
                    is_error = true;
                    crate::common::make_privacy_mode_msg_with_details(
                        back_notification::PrivacyModeState::PrvOffFailed,
                        "Not supported".to_string(),
                        impl_key,
                    )
                }
            }
        };
        if !(suppress_error && is_error) {
            self.send(msg_out).await;
        }
    }""",
    )

    # 4e. [P2] Lock on abrupt video/message send errors (e.g. Wi-Fi drop / laptop lid closed) before lifting privacy curtain
    patch_file(
        root,
        "src/server/connection.rs",
        "P2-lock-on-video-send-err",
        """                    if let Err(err) = conn.stream.send(&value as &Message).await {
                        conn.on_close(&err.to_string(), false).await;
                        break;
                    }""",
        """                    if let Err(err) = conn.stream.send(&value as &Message).await {
                        conn.on_close(&err.to_string(), true).await;
                        break;
                    }""",
    )

    patch_file(
        root,
        "src/server/connection.rs",
        "P2-lock-on-msg-send-err",
        """                    let msg: &Message = &msg;
                    if let Err(err) = conn.stream.send(msg).await {
                        conn.on_close(&err.to_string(), false).await;
                        break;
                    }""",
        """                    let msg: &Message = &msg;
                    if let Err(err) = conn.stream.send(msg).await {
                        conn.on_close(&err.to_string(), true).await;
                        break;
                    }""",
    )

    # 4f. [P2] Zero-flash disconnect order: lock screen BEFORE lifting privacy black overlay on abrupt loop exit
    patch_file(
        root,
        "src/server/connection.rs",
        "P2-zero-flash-disconnect-order",
        """        if let Some(video_privacy_conn_id) = privacy_mode::get_privacy_mode_conn_id() {
            if video_privacy_conn_id == id {
                let _ = Self::turn_off_privacy_to_msg(id, String::new());
            }
        }""",
        """        if !conn.closed && conn.is_authed_remote_conn() {
            conn.on_close("End", true).await;
        }
        if let Some(video_privacy_conn_id) = privacy_mode::get_privacy_mode_conn_id() {
            if video_privacy_conn_id == id {
                let _ = Self::turn_off_privacy_to_msg(id, String::new());
            }
        }""",
    )

    # 4f. [P2+P3] on_close: guard auto-lock to interactive remote sessions, skip locking if another remote controller is still active, wait 350ms before dropping Windows privacy screen, and lock Android via AccessibilityService
    patch_file(
        root,
        "src/server/connection.rs",
        "P2-authed-has-other-remote",
        """        pub fn session_reconnected(id: i32, key: &SessionKey) -> bool {
            let conns = AUTHED_CONNS.lock().unwrap();
            conns
                .iter()
                .any(|c| Self::is_newer_session_remote(c, id, key))
        }""",
        """        pub fn session_reconnected(id: i32, key: &SessionKey) -> bool {
            let conns = AUTHED_CONNS.lock().unwrap();
            conns
                .iter()
                .any(|c| Self::is_newer_session_remote(c, id, key))
        }

        pub fn has_other_remote_conn(exclude_id: i32) -> bool {
            let conns = AUTHED_CONNS.lock().unwrap();
            conns
                .iter()
                .any(|c| c.conn_id != exclude_id && c.conn_type == AuthConnType::Remote)
        }""",
    )

    patch_file(
        root,
        "src/server/connection.rs",
        "P2P3-on-close-lock",
        """        if lock
            && self.lock_after_session_end
            && self.keyboard
            && !raii::AuthedConnID::session_reconnected(self.inner.id(), &self.session_key())
        {
            #[cfg(target_os = "macos")]
            privacy_mode::macos::turn_off_before_lock(self.inner.id());
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            lock_screen().await;
        }""",
        """        if lock
            && self.lock_after_session_end
            && self.is_authed_remote_conn()
            && self.keyboard
            && !self.disable_keyboard
            && !raii::AuthedConnID::session_reconnected(self.inner.id(), &self.session_key())
            && !raii::AuthedConnID::has_other_remote_conn(self.inner.id())
        {
            #[cfg(target_os = "macos")]
            privacy_mode::macos::turn_off_before_lock(self.inner.id());
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                lock_screen().await;
                #[cfg(windows)]
                if privacy_mode::is_in_privacy_mode() {
                    sleep(0.35).await;
                }
            }
            #[cfg(target_os = "android")]
            {
                let _ = scrap::android::call_main_service_set_by_name("lock_screen", None, None);
            }
        }""",
    )

    # 5. [P2] Seed controller default display setting: lock_after_session_end = Y (user can still toggle off)
    patch_file(
        root,
        "src/common.rs",
        "P2-default-lock-after-session-end",
        """pub fn load_custom_client() {
    #[cfg(debug_assertions)]""",
        """pub fn load_custom_client() {
    {
        let mut defaults = config::DEFAULT_DISPLAY_SETTINGS.write().unwrap();
        defaults
            .entry("lock_after_session_end".to_owned())
            .or_insert_with(|| "Y".to_owned());
        defaults
            .entry("lock-after-session-end".to_owned())
            .or_insert_with(|| "Y".to_owned());
    }
    #[cfg(debug_assertions)]""",
    )

    # 6a. [P3] Android MainService.kt: handle rustSetByName("lock_screen") via GLOBAL_ACTION_LOCK_SCREEN (API 28+)
    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/MainService.kt",
        "P3-android-lock-screen-handler",
        """            "stop_capture" -> {
                Log.d(logTag, "from rust:stop_capture")
                stopCapture()
            }""",
        """            "stop_capture" -> {
                Log.d(logTag, "from rust:stop_capture")
                stopCapture()
            }
            "lock_screen" -> {
                Log.d(logTag, "from rust:lock_screen")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    Handler(Looper.getMainLooper()).post {
                        InputService.ctx?.performGlobalAction(
                            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN
                        )
                    }
                }
            }""",
    )

    # 6b. [P3] Expose "Lock after session end" toggle in controller toolbar for Android peers too
    patch_file(
        root,
        "flutter/lib/common/widgets/toolbar.dart",
        "P3-toolbar-allow-android-lock-toggle",
        """  // lock after session end
  if (isDefaultConn && ffiModel.keyboard && !ffiModel.isPeerAndroid) {""",
        """  // lock after session end
  if (isDefaultConn && ffiModel.keyboard) {""",
    )

    # 7a. [P4] Android Gradle: enable AIDL, bump minSdkVersion 22->24 (required by Shizuku 13.1.5), add Shizuku deps
    patch_file(
        root,
        "flutter/android/app/build.gradle",
        "P4-gradle-aidl",
        """android {
    namespace "com.carriez.flutter_hbb"
    compileSdkVersion 36""",
        """android {
    namespace "com.carriez.flutter_hbb"
    compileSdkVersion 36
    buildFeatures {
        aidl = true
    }""",
    )

    patch_file(
        root,
        "flutter/android/app/build.gradle",
        "P4-gradle-minsdk",
        """        applicationId "com.carriez.flutter_hbb"
        minSdkVersion 22""",
        """        applicationId "com.carriez.flutter_hbb"
        minSdkVersion 24""",
    )

    patch_file(
        root,
        "flutter/android/app/build.gradle",
        "P4-gradle-shizuku-deps",
        """    implementation "rustls:rustls-platform-verifier:0.1.1"
}""",
        """    implementation "rustls:rustls-platform-verifier:0.1.1"
    implementation 'dev.rikka.shizuku:api:13.1.5'
    implementation 'dev.rikka.shizuku:provider:13.1.5'
}""",
    )

    # 7b. [P4] AndroidManifest.xml: declare ShizukuProvider
    patch_file(
        root,
        "flutter/android/app/src/main/AndroidManifest.xml",
        "P4-manifest-shizuku-provider",
        """        <service
            android:name=".FloatingWindowService"
            android:enabled="true" />""",
        """        <service
            android:name=".FloatingWindowService"
            android:enabled="true" />

        <provider
            android:name="rikka.shizuku.ShizukuProvider"
            android:authorities="${applicationId}.shizuku"
            android:enabled="true"
            android:exported="true"
            android:multiprocess="false"
            android:permission="android.permission.INTERACT_ACROSS_USERS_FULL" />""",
    )

    # 7c. [P4] ProGuard rules: keep Shizuku UserService & AIDL stubs from R8 shrinking/obfuscation
    patch_file(
        root,
        "flutter/android/app/proguard-rules",
        "P4-proguard-shizuku",
        """-keep, includedescriptorclasses class org.rustls.platformverifier.** { *; }""",
        """-keep, includedescriptorclasses class org.rustls.platformverifier.** { *; }

# Keep Shizuku UserService & AIDL interface for Android physical screen-off (P4)
-keep class com.carriez.flutter_hbb.DisplayPowerUserService { *; }
-keep class com.carriez.flutter_hbb.IDisplayPowerService { *; }
-keep class com.carriez.flutter_hbb.IDisplayPowerService$** { *; }
-keep class rikka.shizuku.** { *; }""",
    )

    # 7d. [P4] MainService.kt: handle privacy_on / privacy_off & cleanup on onDestroy
    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/MainService.kt",
        "P4-mainservice-privacy-commands",
        """            "half_scale" -> {
                val halfScale = arg1.toBoolean()""",
        """            "privacy_on" -> {
                Log.d(logTag, "from rust:privacy_on ($arg1)")
                AndroidPrivacyHelper.enterPrivacyMode(this, arg1.ifEmpty { "default" })
            }
            "privacy_off" -> {
                Log.d(logTag, "from rust:privacy_off ($arg1, conn=$arg2)")
                AndroidPrivacyHelper.exitPrivacyMode(this, arg1 == "keep_off", arg2.ifEmpty { null })
            }
            "half_scale" -> {
                val halfScale = arg1.toBoolean()""",
    )

    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/MainService.kt",
        "P4-mainservice-ondestroy-cleanup",
        """    override fun onDestroy() {
        checkMediaPermission()
        stopService(Intent(this, FloatingWindowService::class.java))
        super.onDestroy()
    }""",
        """    override fun onDestroy() {
        AndroidPrivacyHelper.exitPrivacyMode(this, false)
        checkMediaPermission()
        stopService(Intent(this, FloatingWindowService::class.java))
        super.onDestroy()
    }""",
    )

    # 7e. [P4] MainActivity.kt: expose Shizuku status/request/toggle over mChannel
    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/MainActivity.kt",
        "P4-mainactivity-shizuku-channel",
        """                "try_sync_clipboard" -> {
                    rdClipboardManager?.syncClipboard(true)
                    result.success(true)
                }""",
        """                "try_sync_clipboard" -> {
                    rdClipboardManager?.syncClipboard(true)
                    result.success(true)
                }
                "shizuku_status" -> {
                    result.success(AndroidPrivacyHelper.getStatusMap(this))
                }
                "shizuku_request" -> {
                    result.success(AndroidPrivacyHelper.requestShizukuPermission())
                }
                "shizuku_set_enabled" -> {
                    val enabled = call.arguments as? Boolean ?: true
                    AndroidPrivacyHelper.setShizukuScreenOffEnabled(this, enabled)
                    result.success(true)
                }""",
    )

    # 7f. [P4] Rust connection.rs: auto-trigger Android privacy_on on interactive session & privacy_off on close
    patch_file(
        root,
        "src/server/connection.rs",
        "P4-rust-connection-field",
        """    lock_after_session_end: bool,
    show_remote_cursor: bool,""",
        """    lock_after_session_end: bool,
    #[cfg(target_os = "android")]
    android_privacy_pending: bool,
    show_remote_cursor: bool,""",
    )

    patch_file(
        root,
        "src/server/connection.rs",
        "P4-rust-connection-init",
        """            show_remote_cursor: false,
            follow_remote_cursor: false,""",
        """            #[cfg(target_os = "android")]
            android_privacy_pending: true,
            show_remote_cursor: false,
            follow_remote_cursor: false,""",
    )

    patch_file(
        root,
        "src/server/connection.rs",
        "P4-rust-android-privacy-tick",
        """                    raii::AuthedConnID::check_wake_lock_on_setting_changed();""",
        """                    #[cfg(target_os = "android")]
                    if conn.android_privacy_pending
                        && conn.is_authed_remote_conn()
                        && conn.keyboard
                        && !conn.disable_keyboard
                    {
                        conn.android_privacy_pending = false;
                        let conn_id = conn.inner.id().to_string();
                        let _ = scrap::android::call_main_service_set_by_name(
                            "privacy_on",
                            Some(&conn_id),
                            None,
                        );
                        conn.send(crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOnSucceeded,
                            "privacy_mode_impl_mag".to_owned(),
                        ))
                        .await;
                    }
                    raii::AuthedConnID::check_wake_lock_on_setting_changed();""",
    )

    patch_file(
        root,
        "src/server/connection.rs",
        "P4-rust-android-on-close-privacy-off",
        """        #[cfg(any(target_os = "android", target_os = "ios"))]
        let data = ipc::Data::Close;""",
        """        #[cfg(target_os = "android")]
        if self.is_authed_remote_conn() {
            let keep_off = if lock
                && self.lock_after_session_end
                && self.keyboard
                && !self.disable_keyboard
                && !raii::AuthedConnID::has_other_remote_conn(self.inner.id())
            {
                Some("keep_off")
            } else {
                None
            };
            let conn_id = self.inner.id().to_string();
            let _ = scrap::android::call_main_service_set_by_name(
                "privacy_off",
                keep_off,
                Some(&conn_id),
            );
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        let data = ipc::Data::Close;""",
    )

    # 7g. [P4] Android UI: add Shizuku true physical screen-off status & authorization row in Permissions card
    patch_file(
        root,
        "flutter/lib/mobile/pages/server_page.dart",
        "P4-android-ui-shizuku-row",
        """          PermissionRow(
            translate("Enable clipboard"),
            serverModel.clipboardOk,
            serverModel.toggleClipboard,
            enabled: !permissionChangeLocked,
          ),
        ]));""",
        """          PermissionRow(
            translate("Enable clipboard"),
            serverModel.clipboardOk,
            serverModel.toggleClipboard,
            enabled: !permissionChangeLocked,
          ),
          if (isAndroid) const _ShizukuPrivacyTile(),
        ]));""",
    )

    patch_file(
        root,
        "flutter/lib/mobile/pages/server_page.dart",
        "P4-android-ui-shizuku-widget",
        """void showScamWarning(BuildContext context, ServerModel serverModel) {
  showDialog(
    context: context,
    builder: (BuildContext context) {
      return ScamWarningDialog(serverModel: serverModel);
    },
  );
}""",
        """void showScamWarning(BuildContext context, ServerModel serverModel) {
  showDialog(
    context: context,
    builder: (BuildContext context) {
      return ScamWarningDialog(serverModel: serverModel);
    },
  );
}

class _ShizukuPrivacyTile extends StatefulWidget {
  const _ShizukuPrivacyTile({Key? key}) : super(key: key);

  @override
  State<_ShizukuPrivacyTile> createState() => _ShizukuPrivacyTileState();
}

class _ShizukuPrivacyTileState extends State<_ShizukuPrivacyTile>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('mChannel');
  bool _running = false;
  bool _granted = false;
  bool _enabled = true;
  bool _toggling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    try {
      final dynamic res = await _channel.invokeMethod("shizuku_status");
      if (res is Map && mounted) {
        setState(() {
          _running = res["running"] == true;
          _granted = res["granted"] == true;
          _enabled = res["enabled"] != false;
        });
      }
    } catch (_) {}
  }

  Future<void> _setEnabled(bool next) async {
    if (_toggling) return;
    _toggling = true;
    try {
      await _channel.invokeMethod("shizuku_set_enabled", next);
      await _refresh();
    } finally {
      _toggling = false;
    }
  }

  Future<void> _handleTap() async {
    if (_toggling) return;
    _toggling = true;
    try {
      if (!_running) {
        await _refresh();
        if (!_running) {
          showToast("Shizuku 未运行：远控时将自动使用极暗背光防偷窥兜底；启动 Shizuku 后点击此处授权即可开启物理真熄屏");
        }
        return;
      }
      if (!_granted) {
        await _channel.invokeMethod("shizuku_request");
        Future.delayed(const Duration(seconds: 1), _refresh);
        Future.delayed(const Duration(seconds: 3), _refresh);
        return;
      }
      final next = !_enabled;
      await _channel.invokeMethod("shizuku_set_enabled", next);
      await _refresh();
    } finally {
      _toggling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = !_running
        ? "Shizuku 未运行（自动启用极暗背光兜底 · 点击刷新）"
        : (!_granted
            ? "Shizuku 运行中 · 点击一键授权开启物理真熄屏"
            : (_enabled
                ? "已就绪 · 远控自动关闭物理屏幕（点击切换）"
                : "已授权但暂停 · 当前使用极暗背光兜底（点击开启）"));
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: const Text("防偷窥真熄屏 (Shizuku)"),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: _running && _granted
          ? Switch(
              value: _enabled,
              onChanged: (v) => _setEnabled(v),
            )
          : TextButton(
              onPressed: _handleTap,
              child: Text(_running ? "授权" : "刷新"),
            ),
      onTap: _running && _granted ? () => _setEnabled(!_enabled) : _handleTap,
    );
  }
}""",
    )

    # 8. [P5] Windows Desktop Home: integrate 1-click USB Android privacy console (scrcpy)
    patch_file(
        root,
        "flutter/lib/desktop/pages/desktop_home_page.dart",
        "P5-win-scrcpy-import",
        """import '../widgets/button.dart';""",
        """import '../widgets/button.dart';
import '../widgets/scrcpy_usb_dialog.dart';""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/pages/desktop_home_page.dart",
        "P5-win-scrcpy-button-slot",
        """      if (!isOutgoingOnly) buildIDBoard(context),
      if (!isOutgoingOnly) buildPasswordBoard(context),""",
        """      if (!isOutgoingOnly) buildIDBoard(context),
      if (!isOutgoingOnly) buildPasswordBoard(context),
      if (isWindows) buildScrcpyUsbButton(context),""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/pages/desktop_home_page.dart",
        "P5-win-scrcpy-button-builder",
        """  buildRightPane(BuildContext context) {""",
        """  Widget buildScrcpyUsbButton(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: SizedBox(
        width: double.infinity,
        child: Tooltip(
          message: 'USB 安卓物理真熄屏操控 (scrcpy -Sw) & 一键 ADB 授权/激活 Shizuku',
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              alignment: Alignment.centerLeft,
            ),
            icon: const Icon(Icons.smartphone, size: 16),
            label: const Text(
              'USB 手机熄屏',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13),
            ),
            onPressed: () => showScrcpyUsbControlDialog(context),
          ),
        ),
      ),
    );
  }

  buildRightPane(BuildContext context) {""",
    )

    # 9a. [P6] Windows goto_install: automatically request UAC elevation before opening InstallPage
    patch_file(
        root,
        "src/ui_interface.rs",
        "P6-uac-goto-install",
        """#[inline]
pub fn goto_install() {
    allow_err!(crate::run_me(vec!["--install"]));
    std::process::exit(0);
}""",
        """#[inline]
pub fn goto_install() {
    #[cfg(windows)]
    if !crate::platform::windows::is_elevated(None).unwrap_or(false) {
        match crate::platform::windows::elevate("--install --uac-elevated") {
            Ok(true) => std::process::exit(0),
            Ok(false) => {
                log::info!("Windows UAC elevation for --install was cancelled by user");
                return;
            }
            Err(err) => {
                log::warn!("Failed to auto-elevate --install via UAC: {err:#}");
            }
        }
    }
    allow_err!(crate::run_me(vec!["--install"]));
    std::process::exit(0);
}""",
    )

    # 9b. [P6] Windows core_main: automatically elevate --install / --uninstall / --silent-install via UAC
    patch_file(
        root,
        "src/core_main.rs",
        "P6-uac-core-main",
        """    if config::is_disable_installation() {
        args.retain(|arg| arg != "--install");
        flutter_args.retain(|arg| arg != "--install");
    }""",
        """    if config::is_disable_installation() {
        args.retain(|arg| arg != "--install");
        flutter_args.retain(|arg| arg != "--install");
    }
    #[cfg(windows)]
    if args.first().is_some_and(|arg| {
        matches!(
            arg.as_str(),
            "--install"
                | "--uninstall"
                | "--silent-install"
                | "--after-install"
                | "--before-uninstall"
        )
    }) && !args.iter().any(|arg| arg == "--uac-elevated")
        && !crate::platform::windows::is_elevated(None).unwrap_or(false)
    {
        let mut elevate_args: Vec<String> = args
            .iter()
            .map(|arg| {
                if arg.contains(' ') || arg.contains('\\t') {
                    format!("\\"{}\\"", arg.replace('"', "\\\\\\""))
                } else {
                    arg.clone()
                }
            })
            .collect();
        elevate_args.push("--uac-elevated".to_owned());
        let joined = elevate_args.join(" ");
        match crate::platform::windows::elevate(&joined) {
            Ok(true) | Ok(false) => return None,
            Err(err) => {
                log::warn!("Failed to auto-elevate installer command `{joined}` via UAC: {err:#}");
            }
        }
    }""",
    )

    # 10. [P7] Android InputService.kt: Shizuku hardware keyboard injection + wireless blind PIN/unlock payload
    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/InputService.kt",
        "P7-inputservice-companion-prefix",
        """    companion object {
        var ctx: InputService? = null
        val isOpen: Boolean
            get() = ctx != null
    }""",
        r"""    companion object {
        private const val SHIZUKU_BLIND_PREFIX = "\u001eRDSK_SHIZUKU_BLIND:"
        var ctx: InputService? = null
        val isOpen: Boolean
            get() = ctx != null
    }""",
    )

    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/InputService.kt",
        "P7-inputservice-shizuku-keyboard",
        """    @RequiresApi(Build.VERSION_CODES.N)
    fun onKeyEvent(data: ByteArray) {
        val keyEvent = KeyEvent.parseFrom(data)
        val keyboardMode = keyEvent.getMode()

        var textToCommit: String? = null

        // [down] indicates the key's state(down or up).
        // [press] indicates a click event(down and up).
        // https://github.com/rustdesk/rustdesk/blob/3a7594755341f023f56fa4b6a43b60d6b47df88d/flutter/lib/models/input_model.dart#L688
        if (keyEvent.hasSeq()) {
            textToCommit = keyEvent.getSeq()
        } else if (keyboardMode == KeyboardMode.Legacy) {
            if (keyEvent.hasChr() && (keyEvent.getDown() || keyEvent.getPress())) {
                val chr = keyEvent.getChr()
                if (chr != null) {
                    textToCommit = String(Character.toChars(chr))
                }
            }
        } else if (keyboardMode == KeyboardMode.Translate) {
        } else {
        }

        Log.d(logTag, "onKeyEvent $keyEvent textToCommit:$textToCommit")

        var ke: KeyEventAndroid? = null
        if (Build.VERSION.SDK_INT < 33 || textToCommit == null) {
            ke = KeyEventConverter.toAndroidKeyEvent(keyEvent)
        }
        ke?.let { event ->
            if (tryHandleVolumeKeyEvent(event)) {
                return
            } else if (tryHandlePowerKeyEvent(event)) {
                return
            }
        }""",
        r"""    @RequiresApi(Build.VERSION_CODES.N)
    fun onKeyEvent(data: ByteArray) {
        val keyEvent = KeyEvent.parseFrom(data)
        val keyboardMode = keyEvent.getMode()

        // [P7] Intercept wireless Shizuku blind PIN/unlock control payload BEFORE logging
        // so masked PIN/password keycodes never appear in logcat or leak into text fields.
        if (keyEvent.hasSeq()) {
            val rawSeq = keyEvent.getSeq()
            if (rawSeq.startsWith(SHIZUKU_BLIND_PREFIX)) {
                handleShizukuBlindPayload(rawSeq.substring(SHIZUKU_BLIND_PREFIX.length))
                return
            }
        }

        var textToCommit: String? = null

        // [down] indicates the key's state(down or up).
        // [press] indicates a click event(down and up).
        // https://github.com/rustdesk/rustdesk/blob/3a7594755341f023f56fa4b6a43b60d6b47df88d/flutter/lib/models/input_model.dart#L688
        if (keyEvent.hasSeq()) {
            textToCommit = keyEvent.getSeq()
        } else if (keyEvent.hasChr() && (keyEvent.getDown() || keyEvent.getPress())) {
            val chr = keyEvent.getChr()
            if (chr != null && chr > 0) {
                textToCommit = String(Character.toChars(chr))
            }
        } else if (keyboardMode == KeyboardMode.Translate) {
        } else {
        }

        Log.d(logTag, "onKeyEvent $keyEvent textToCommit:$textToCommit")

        var ke: KeyEventAndroid? = null
        if (Build.VERSION.SDK_INT < 33 || textToCommit == null) {
            ke = KeyEventConverter.toAndroidKeyEvent(keyEvent)
        }
        ke?.let { event ->
            if (tryHandleVolumeKeyEvent(event)) {
                return
            } else if (tryHandlePowerKeyEvent(event)) {
                return
            }
        }

        // [P7] Hardware-level key injection via Shizuku (UID 2000 InputManager.injectInputEvent):
        // Enables PC keyboard & numpad mapping on Android 13-15 lock screen PIN pads, Alipay/WeChat/bank
        // FLAG_SECURE payment screens, and apps without an active Accessibility InputConnection.
        // Non-ASCII text (e.g. Chinese IME characters) continues to use inputConnection.commitText below.
        if (AndroidPrivacyHelper.isShizukuGranted()) {
            // Skip the paired KEY_UP of a character event whose KEY_DOWN already injected DOWN+UP.
            if (textToCommit == null && keyEvent.hasChr() && !keyEvent.getDown() && !keyEvent.getPress()) {
                return
            }
            val asciiText = textToCommit?.takeIf {
                it.isNotEmpty() && it.all { ch -> ch.code in 0x20..0x7E || ch == '\n' || ch == '\t' }
            }
            if (asciiText != null) {
                if (AndroidPrivacyHelper.injectAsciiText(this, asciiText)) {
                    return
                }
            } else if (textToCommit == null) {
                val hardwareEvent = ke ?: KeyEventConverter.toAndroidKeyEvent(keyEvent)
                if (hardwareEvent.keyCode > 0) {
                    val okDown = AndroidPrivacyHelper.injectKeyEvent(
                        this,
                        hardwareEvent.action,
                        hardwareEvent.keyCode,
                        hardwareEvent.metaState
                    )
                    if (okDown) {
                        if (keyEvent.getPress() && hardwareEvent.action == KeyEventAndroid.ACTION_DOWN) {
                            AndroidPrivacyHelper.injectKeyEvent(
                                this,
                                KeyEventAndroid.ACTION_UP,
                                hardwareEvent.keyCode,
                                hardwareEvent.metaState
                            )
                        }
                        return
                    }
                }
            }
        }""",
    )

    patch_file(
        root,
        "flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/InputService.kt",
        "P7-inputservice-blind-handler",
        """    private fun tryHandleVolumeKeyEvent(event: KeyEventAndroid): Boolean {""",
        """    private fun handleShizukuBlindPayload(payload: String) {
        // Format: <mode>:<pressEnter 0|1>:<delayMs>:<comma-separated keycodes>
        val parts = payload.split(":", limit = 4)
        if (parts.size < 4) return
        val unlockMode = parts[0] == "unlock"
        val pressEnter = parts[1] == "1"
        val delayMs = parts[2].toIntOrNull() ?: 80
        val keyCodes = parts[3]
            .split(",")
            .mapNotNull { it.trim().toIntOrNull() }
            .filter { it > 0 }
            .toIntArray()
        if (keyCodes.isEmpty() && !unlockMode && !pressEnter) return
        AndroidPrivacyHelper.runBlindInputAsync(this, unlockMode, keyCodes, pressEnter, delayMs)
    }

    private fun tryHandleVolumeKeyEvent(event: KeyEventAndroid): Boolean {""",
    )

    # 11. [P8] Zero-ADB blind-operation screenshot overlay & positioning box (Desktop & Mobile)
    patch_file(
        root,
        "flutter/lib/desktop/widgets/remote_toolbar.dart",
        "P8-desktop-toolbar-import",
        """import '../../common/shared_state.dart';
import './popup_menu.dart';""",
        """import '../../common/shared_state.dart';
import '../../common/widgets/blind_overlay.dart';
import './popup_menu.dart';""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/widgets/remote_toolbar.dart",
        "P8-desktop-toolbar-slot",
        """    if (!isWebDesktop) {
      toolbarItems.add(_MobileActionMenu(ffi: widget.ffi));
    }""",
        """    if (!isWebDesktop) {
      toolbarItems.add(_MobileActionMenu(ffi: widget.ffi));
    }
    if (!isWeb) {
      toolbarItems.add(_BlindOverlayMenu(id: widget.id, ffi: widget.ffi));
      toolbarItems.add(_ShizukuBlindInputMenu(ffi: widget.ffi));
    }""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/widgets/remote_toolbar.dart",
        "P8-desktop-toolbar-widget",
        """class _MobileActionMenu extends StatelessWidget {
  final FFI ffi;
  const _MobileActionMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (!ffi.ffiModel.isPeerAndroid) return Offstage();
    return Obx(() => _IconMenuButton(
          assetName: 'assets/actions_mobile.svg',
          tooltip: 'Mobile Actions',
          onPressed: () => ffi.dialogManager.setMobileActionsOverlayVisible(
              !ffi.dialogManager.mobileActionsOverlayVisible.value),
          color: ffi.dialogManager.mobileActionsOverlayVisible.isTrue
              ? _ToolbarTheme.blueColor
              : _ToolbarTheme.inactiveColor,
          hoverColor: ffi.dialogManager.mobileActionsOverlayVisible.isTrue
              ? _ToolbarTheme.hoverBlueColor
              : _ToolbarTheme.hoverInactiveColor,
        ));
  }
}""",
        """class _MobileActionMenu extends StatelessWidget {
  final FFI ffi;
  const _MobileActionMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (!ffi.ffiModel.isPeerAndroid) return Offstage();
    return Obx(() => _IconMenuButton(
          assetName: 'assets/actions_mobile.svg',
          tooltip: 'Mobile Actions',
          onPressed: () => ffi.dialogManager.setMobileActionsOverlayVisible(
              !ffi.dialogManager.mobileActionsOverlayVisible.value),
          color: ffi.dialogManager.mobileActionsOverlayVisible.isTrue
              ? _ToolbarTheme.blueColor
              : _ToolbarTheme.inactiveColor,
          hoverColor: ffi.dialogManager.mobileActionsOverlayVisible.isTrue
              ? _ToolbarTheme.hoverBlueColor
              : _ToolbarTheme.hoverInactiveColor,
        ));
  }
}

class _BlindOverlayMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  const _BlindOverlayMenu({Key? key, required this.id, required this.ffi})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final state = BlindOverlayManager.instance.session(id);
    return Obx(() {
      final active = state.visible.isTrue;
      return _IconMenuButton(
        icon: SizedBox(
          width: _ToolbarTheme.buttonSize,
          height: _ToolbarTheme.buttonSize,
          child: const Icon(
            Icons.crop_free,
            color: Colors.white,
            size: 17,
          ),
        ),
        tooltip: '黑屏盲操定位框 (上传参考截图)',
        onPressed: state.toggleVisibility,
        color: active ? _ToolbarTheme.blueColor : _ToolbarTheme.inactiveColor,
        hoverColor: active
            ? _ToolbarTheme.hoverBlueColor
            : _ToolbarTheme.hoverInactiveColor,
      );
    });
  }
}

class _ShizukuBlindInputMenu extends StatelessWidget {
  final FFI ffi;
  const _ShizukuBlindInputMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (!ffi.ffiModel.isPeerAndroid) return const Offstage();
    return _IconMenuButton(
      icon: SizedBox(
        width: _ToolbarTheme.buttonSize,
        height: _ToolbarTheme.buttonSize,
        child: const Icon(
          Icons.dialpad,
          color: Colors.white,
          size: 16,
        ),
      ),
      tooltip: '黑屏 Shizuku 无线键入 / 锁屏解锁',
      onPressed: () => showShizukuBlindInputDialog(context, ffi),
      color: _ToolbarTheme.inactiveColor,
      hoverColor: _ToolbarTheme.hoverInactiveColor,
    );
  }
}""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/pages/remote_page.dart",
        "P8-desktop-remote-import",
        """import '../../consts.dart';
import '../../common/widgets/overlay.dart';""",
        """import '../../consts.dart';
import '../../common/widgets/blind_overlay.dart';
import '../../common/widgets/overlay.dart';""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/pages/remote_page.dart",
        "P8-desktop-remote-dispose",
        """    _ffi.textureModel.onRemotePageDispose(closeSession);""",
        """    _ffi.textureModel.onRemotePageDispose(closeSession);
    if (closeSession) {
      BlindOverlayManager.instance.disposeSession(widget.id);
    }""",
    )

    patch_file(
        root,
        "flutter/lib/desktop/pages/remote_page.dart",
        "P8-desktop-remote-layer",
        """              // Use Overlay to enable rebuild every time on menu button click.""",
        """              if (!isWeb)
                BlindOverlayLayer(
                  id: widget.id,
                  ffi: _ffi,
                ),
              // Use Overlay to enable rebuild every time on menu button click.""",
    )

    patch_file(
        root,
        "flutter/lib/mobile/pages/remote_page.dart",
        "P8-mobile-remote-import",
        """import '../../common.dart';
import '../../common/widgets/overlay.dart';""",
        """import '../../common.dart';
import '../../common/widgets/blind_overlay.dart';
import '../../common/widgets/overlay.dart';""",
    )

    patch_file(
        root,
        "flutter/lib/mobile/pages/remote_page.dart",
        "P8-mobile-remote-dispose",
        """    removeSharedStates(widget.id);""",
        """    removeSharedStates(widget.id);
    BlindOverlayManager.instance.disposeSession(widget.id);""",
    )

    patch_file(
        root,
        "flutter/lib/mobile/pages/remote_page.dart",
        "P8-mobile-remote-layer",
        """  Widget withKeyHelpTools(Widget body) => Stack(children: [
        Positioned.fill(child: body),
        Obx(() {""",
        """  Widget withKeyHelpTools(Widget body) => Stack(children: [
        Positioned.fill(child: body),
        if (!isWeb)
          BlindOverlayLayer(
            id: widget.id,
            ffi: gFFI,
            isMobileView: true,
          ),
        Obx(() {""",
    )

    patch_file(
        root,
        "flutter/lib/mobile/pages/remote_page.dart",
        "P8-mobile-remote-menu",
        """    final List<PopupMenuEntry<int>> more = [
      ...mobileActionMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (mobileActionMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + mobileActionMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < mobileActionMenus.length) {
          mobileActionMenus[index].onPressed?.call();
        } else if (index < mobileActionMenus.length + more.length) {
          menus[index - mobileActionMenus.length].onPressed?.call();
        }
      }
    }();""",
        """    final blindOverlayMenus = isWeb
        ? <TTextMenu>[]
        : [
            TTextMenu(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.crop_free, size: 18),
                  const SizedBox(width: 8),
                  Text(BlindOverlayManager.instance
                          .session(id)
                          .visible
                          .isTrue
                      ? '隐藏黑屏盲操定位框'
                      : '黑屏盲操定位框 (上传截图)'),
                ],
              ),
              onPressed: () {
                setState(() => _showEdit = false);
                BlindOverlayManager.instance.session(id).toggleVisibility();
              },
            ),
            if (gFFI.ffiModel.isPeerAndroid)
              TTextMenu(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(Icons.dialpad, size: 18),
                    SizedBox(width: 8),
                    Text('黑屏 Shizuku 无线键入 / 锁屏解锁'),
                  ],
                ),
                onPressed: () {
                  setState(() => _showEdit = false);
                  showShizukuBlindInputDialog(context, gFFI);
                },
              ),
          ];
    final leadingMenus = [...blindOverlayMenus, ...mobileActionMenus];

    final List<PopupMenuEntry<int>> more = [
      ...leadingMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (leadingMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + leadingMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < leadingMenus.length) {
          leadingMenus[index].onPressed?.call();
        } else if (index < leadingMenus.length + menus.length) {
          menus[index - leadingMenus.length].onPressed?.call();
        }
      }
    }();""",
    )

    # Optional [E4]: Keep :21114 port on https:// API URLs
    if args.allow_https_21114:
        patch_file(
            root,
            "src/common.rs",
            "E4-allow-https-21114",
            """    if res.starts_with("https")
        && res.ends_with(":21114")
        && get_builtin_option(keys::OPTION_ALLOW_HTTPS_21114) != "Y"
    {
        return res.replace(":21114", "");
    }""",
            """    // Custom patch [E4]: keep explicit :21114 port for self-hosted HTTPS API servers.""",
        )

    print("All selected patches verified successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
