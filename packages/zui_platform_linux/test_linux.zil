// Unit tests for zui_platform_linux: real libc dlopen/dlsym runtime probing,
// Wayland xdg_positioner, wp-fractional-scale-v1, wl_data_offer clipboard,
// zwp_text_input_v3 Chinese IME, wl_shm BGRA8888 presentation, AT-SPI bridge, and Vulkan backend.

import lib as zlinux;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_text;
import std.string as string;

extern "C" fn fork() -> i32;
extern "C" fn _exit(status: i32);
extern "C" fn waitpid(pid: i32, status: i32~&, options: i32) -> i32;
extern "C" fn usleep(usec: u32) -> i32;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn test_linux_runtime_probe_wayland_vulkan_and_fonts() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    // Both libwayland-client.so.0 and libvulkan.so.1 are installed on this Linux host.
    if !probe.wayland_lib_loaded { return 1; }
    if !probe.wayland_has_connect || !probe.wayland_has_disconnect { return 2; }
    if !probe.vulkan_lib_loaded { return 3; }

    // Vulkan API version from real vkEnumerateInstanceVersion must be >= 1.0.
    let major = zlinux.vk_version_major(probe.vulkan_api_version);
    if major < 1u32 { return 4; }
    // System fonts under /usr/share/fonts must be discovered.
    if probe.font_count <= 0 || probe.font_paths.len() <= 0 { return 5; }

    // Headless fallback works gracefully when WAYLAND_DISPLAY is unset.
    let wl_connected = probe.wayland_connected;
    let host = zlinux.WaylandHost.new(1u64, 800.0, 600.0, 1.0, probe);
    if !wl_connected && !host.headless_fallback { return 6; }
    return 0;
}

pub fn test_xdg_positioner_lowering_and_configure_roundtrip() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 800.0, 600.0, 1.0, probe);

    let anchor = zui_abi.PopupAnchor {
        anchor_rect_in_parent: zui_abi.RectF.new(640.0, 520.0, 120.0, 32.0),
        preferred_edge: zui_abi.PopupEdge.Bottom,
        align: zui_abi.PopupAlign.Start,
        fallback: zui_abi.PopupFallback.FlipThenSlide,
        offset_x: 0.0,
        offset_y: 4.0,
    };
    let owner = zui_abi.BindingId.new(host.driver.root, 1u32, 1u64, 1u64);
    let spec = host.open_xdg_popup(42u64, owner, anchor, zui_abi.SizeF.new(200.0, 160.0));

    // GM Rule #1: ZERO global screen coordinates; parent-relative anchor preserved.
    if spec.has_global_coords { return 1; }
    if spec.anchor_rect_in_parent.x != 640.0 || spec.anchor_rect_in_parent.y != 520.0 { return 2; }
    if zlinux.xdg_anchor_code(spec.anchor) != zlinux.xdg_anchor_code(zlinux.XdgAnchorEdge.BottomLeft) { return 3; }
    if zlinux.xdg_gravity_code(spec.gravity) != zlinux.xdg_gravity_code(zlinux.XdgGravity.BottomRight) { return 4; }
    let expected_mask = zlinux.xdg_constraint_flip_x() | zlinux.xdg_constraint_flip_y()
        | zlinux.xdg_constraint_slide_x() | zlinux.xdg_constraint_slide_y();
    if spec.constraint_adjustment != expected_mask { return 5; }

    // Compositor xdg_popup.configure(x, y, w, h) flips popup above anchor at parent-relative (600, 356).
    if !host.on_xdg_popup_configure(42u64, 600, 356, 200, 160) { return 6; }
    host.popup_resolved_rect(42u64) match {
        Option.None() => { return 7; }
        Option.Some(r) => {
            if r.x != 600.0 || r.y != 356.0 || r.w != 200.0 || r.h != 160.0 { return 8; }
        }
    };
    return 0;
}

pub fn test_fractional_scale_v1_and_wl_shm_bgra_presentation() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 100.0, 20.0, 1.0, probe);

    // wp-fractional-scale-v1: 150/120 == 1.25x, 180/120 == 1.5x.
    let s125 = host.on_fractional_scale_preferred(150u32);
    if s125 < 1.249 || s125 > 1.251 { return 1; }
    if host.driver.env.scale < 1.249 || host.driver.env.scale > 1.251 { return 2; }
    if host.surface_reconfigure_count != 1 { return 3; }

    let s150 = host.on_fractional_scale_preferred(180u32);
    if s150 < 1.499 || s150 > 1.501 { return 4; }
    if host.surface_reconfigure_count != 2 { return 5; }

    // Render adjacent panels at 1.5x into zui_2d SoftwareSurface and present via wl_shm ARGB8888.
    let phys_w = zui_abi.snap_edge(100.0, s150);
    let phys_h = zui_abi.snap_edge(20.0, s150);
    var surf = zui_2d.SoftwareSurface.new(phys_w, phys_h, s150, host.driver.surface);
    surf.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));

    var dl = zui_2d.DrawList.new();
    let orange = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(220u8, 100u8, 40u8));
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 50.0, 20.0), zui_abi.CornerRadiiF.zero(), orange);
    dl.fill_rect(zui_abi.RectF.new(50.0, 0.0, 50.0, 20.0), zui_abi.CornerRadiiF.zero(), orange);
    surf.rasterize(dl^);

    let expected_sum = surf.checksum_u64();
    let pkt1 = host.present_software(surf^, zui_abi.RectI.new(0, 0, phys_w, phys_h)) match {
        Option.Some(p) => { p }
        Option.None() => { return 6; }
    };
    if pkt1.format != zlinux.wl_shm_format_argb8888() { return 7; }
    if pkt1.buffer_slot != 0 { return 8; }
    if pkt1.checksum_u64 != expected_sum { return 9; }
    if pkt1.bgra_bytes.len() != phys_w * phys_h * 4 { return 10; }
    // First pixel BGRA order: B=40, G=100, R=220, A=255.
    let bs = pkt1.bgra_bytes.as_slice();
    if bs[0] != 40u8 || bs[1] != 100u8 || bs[2] != 220u8 || bs[3] != 255u8 { return 11; }

    // Second frame flips double-buffer slot to 1.
    let pkt2 = host.present_software(surf^, zui_abi.RectI.zero()) match {
        Option.Some(p) => { p }
        Option.None() => { return 12; }
    };
    if pkt2.buffer_slot != 1 || pkt2.frame_seq != 2u64 { return 13; }
    return 0;
}

pub fn test_zwp_text_input_v3_chinese_ime_and_host_view_revocation() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 800.0, 600.0, 1.0, probe);

    let sid = host.driver.mint_text_session_id(1u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 1u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, binding, "你好", 1u64, false);
    session.update_caret_geometry(zui_abi.RectF.new(40.0, 24.0, 2.0, 18.0), host.driver.env.rev);

    host.text_input.enter(sid);
    let geom = host.text_input.sync_cursor_rectangle(session^, host.driver.env.rev);
    let geom_ok = geom.status match { zui_host.GeometryStatus.Valid => { true } _ => { false } };
    if !geom_ok || !host.text_input.cursor_rect_valid { return 1; }

    // 1. Preedit "bei'jing" buffered then applied on done(1).
    host.text_input.on_preedit_string("bei'jing", 8);
    let st1 = host.text_input.on_done(1u32, session~);
    let ok1 = st1 match { zui_host.EditStatus.Accepted => { true } _ => { false } };
    if !ok1 || !session.preedit_active { return 2; }
    if !bytes_eq(session.preedit_bytes(), "bei'jing") { return 3; }
    if session.doc_rev != 1u64 { return 4; } // Preedit MUST NOT mutate committed doc_rev!

    // 2. Commit "北京" + empty preedit on done(2) -> single commit mutation (doc_rev == 2).
    host.text_input.on_commit_string("北京");
    host.text_input.on_preedit_string("", 0);
    let st2 = host.text_input.on_done(2u32, session~);
    let ok2 = st2 match { zui_host.EditStatus.Accepted => { true } _ => { false } };
    if !ok2 || session.preedit_active { return 5; }
    if session.doc_rev != 2u64 { return 6; }
    if !bytes_eq(session.committed_bytes(), "你好北京") { return 7; }

    // 3. HostView swap revokes old text_input connection; late commit MUST be rejected!
    let _ = host.swap_host_view(session~);
    host.text_input.on_commit_string("脏写入");
    let st3 = host.text_input.on_done(3u32, session~);
    let revoked = st3 match { zui_host.EditStatus.SessionRevoked => { true } _ => { false } };
    if !revoked { return 8; }
    if !bytes_eq(session.committed_bytes(), "你好北京") { return 9; }
    return 0;
}

pub fn test_wl_data_offer_async_clipboard_bridge() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 800.0, 600.0, 1.0, probe);

    // 1. Valid user gesture -> async pipe pending -> fulfilled cleanly.
    let g1 = host.driver.mint_gesture_token(1000u64);
    let (r1, oid1) = host.clipboard.request_clipboard_read(host.driver~, g1, 10u64, 1u32, 1u64);
    if oid1 == 0u64 { return 1; }
    if !zlinux.data_offer_state_eq(host.clipboard.offer_state(oid1), zlinux.DataOfferState.PipePending) { return 2; }
    if !host.clipboard.on_pipe_readable(host.driver~, oid1, "粘贴内容-ZUI", true) { return 3; }
    if !zlinux.data_offer_state_eq(host.clipboard.offer_state(oid1), zlinux.DataOfferState.Fulfilled) { return 4; }
    host.driver.services.read_fulfilled_bytes(r1.ticket) match {
        Option.None() => { return 5; }
        Option.Some(text) => {
            if !bytes_eq(string.as_bytes(text^), "粘贴内容-ZUI") { return 6; }
        }
    };

    // 2. Owner revoked before pipe becomes readable -> pipe read MUST be discarded!
    let g2 = host.driver.mint_gesture_token(2000u64);
    let (_, oid2) = host.clipboard.request_clipboard_read(host.driver~, g2, 20u64, 2u32, 1u64);
    if oid2 == 0u64 { return 7; }
    host.clipboard.revoke_owner(host.driver~, 20u64);
    if host.clipboard.on_pipe_readable(host.driver~, oid2, "stale", true) { return 8; }
    if !zlinux.data_offer_state_eq(host.clipboard.offer_state(oid2), zlinux.DataOfferState.Revoked) { return 9; }
    if host.clipboard.discarded_pipe_reads != 1 { return 10; }
    return 0;
}

pub fn test_atspi_bridge_projection_and_stale_binding_rejection() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var tree = zui_host.SemanticsTree.new(root);

    let b_btn = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var flags = zui_host.SemanticsFlags.default_flags();
    flags.focusable = true;
    flags.focused = true;
    tree.push_node(zui_host.SemanticsNode.new(
        7u64,
        b_btn,
        zui_host.SemanticsRole.Button,
        "提交",
        "",
        flags,
        zui_host.act_click() | zui_host.act_focus(),
        0u64
    ));
    let summary = tree.publish_snapshot();

    var atspi = zlinux.AtSpiBridge.new(root);
    atspi.sync_from_tree(tree^, summary);
    if atspi.node_count() != 1 { return 1; }
    let idx = atspi.find_node_index(7u64);
    if idx < 0 { return 2; }
    let node = atspi.nodes.as_slice()[idx]^;
    if node.atspi_role != zlinux.atspi_role_push_button() { return 3; }
    if !bytes_eq(string.as_bytes(node.object_path^), "/org/a11y/atspi/accessible/7") { return 4; }

    // Live BindingId DoAction -> Accepted.
    let ok_out = atspi.dispatch_atspi_action(tree^, 7u64, b_btn, zlinux.AtSpiActionKind.DoAction);
    let accepted = ok_out match { zui_host.SemanticsActionOutcome.Accepted => { true } _ => { false } };
    if !accepted { return 5; }

    // Stale BindingId (wrong binding_gen) -> RejectedRevokedNode!
    let stale_binding = zui_abi.BindingId.new(root, 1u32, 1u64, 99u64);
    let bad_out = atspi.dispatch_atspi_action(tree^, 7u64, stale_binding, zlinux.AtSpiActionKind.DoAction);
    let rejected = bad_out match { zui_host.SemanticsActionOutcome.RejectedRevokedNode => { true } _ => { false } };
    if !rejected { return 6; }

    // Rotating tree_gen on HostView swap rejects stale AT-SPI handle with RejectedStaleTree!
    tree.rotate_generation();
    let stale_tree_out = atspi.dispatch_atspi_action(tree^, 7u64, b_btn, zlinux.AtSpiActionKind.DoAction);
    let stale_tree = stale_tree_out match { zui_host.SemanticsActionOutcome.RejectedStaleTree => { true } _ => { false } };
    if !stale_tree { return 7; }
    return 0;
}

pub fn test_vulkan_render_plan_lowering_and_lifecycle_errors() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 1280.0, 720.0, 1.0, probe);
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    if !vk.lib_loaded || zlinux.vk_version_major(vk.api_version) < 1u32 { return 1; }

    vk.device_state.attach_surface(host.driver.surface);

    // 1. HUD overlay preserves VK_ATTACHMENT_LOAD_OP_LOAD (0), while transient MSAA + stencil
    //    use VK_ATTACHMENT_STORE_OP_DONT_CARE (1) + VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT (64).
    var plan = zui_gfx.RenderPlan.new();
    var p0 = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720)
    );
    p0.color_attachments.push(zui_gfx.AttachmentAccess.transient_msaa_color(
        10u64, 11u64, zui_gfx.PixelFormat.Bgra8UnormSrgb, 4u8, zui_abi.LinearRgba.transparent()
    ));
    p0.depth_stencil = Option.<zui_gfx.AttachmentAccess>.Some(zui_gfx.AttachmentAccess.transient_stencil(12u64));
    let _ = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: p0,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });

    var p1 = zui_gfx.PassDesc.new(
        2u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720)
    );
    p1.color_attachments.push(zui_gfx.AttachmentAccess.preserved_hud_target(11u64, zui_gfx.PixelFormat.Bgra8UnormSrgb));
    let _ = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: p1,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    plan.add_dependency(0, 1, 11u64, 0u32);

    let compiled = vk.compile_render_plan(plan^) match {
        .ok(c) => { c }
        .err(_) => { return 2; }
    };
    if compiled.passes.len() != 2 || compiled.barrier_count != 1 { return 3; }

    let vk_msaa = compiled.passes.as_slice()[0].color_attachments.as_slice()[0];
    if vk_msaa.load_op != zlinux.vk_attachment_load_op_clear() { return 4; }
    if vk_msaa.store_op != zlinux.vk_attachment_store_op_dont_care() { return 5; }
    if (vk_msaa.image_usage_flags & zlinux.vk_image_usage_transient_attachment_bit()) == 0u32 { return 6; }
    vk_msaa.resolve_target_id match {
        Option.Some(tid) => { if tid != 11u64 { return 7; } }
        Option.None() => { return 8; }
    };

    let vk_hud = compiled.passes.as_slice()[1].color_attachments.as_slice()[0];
    if vk_hud.load_op != zlinux.vk_attachment_load_op_load() { return 9; }
    if vk_hud.store_op != zlinux.vk_attachment_store_op_store() { return 10; }

    // 2. VK_ERROR_OUT_OF_DATE_KHR detaches old surface and attaches a new generation.
    let old_surf = host.driver.surface;
    let ood_act = vk.handle_vk_result(host.driver~, zlinux.vk_error_out_of_date_khr(), 1280.0, 720.0, 1.25);
    ood_act match {
        zlinux.VkResultAction.SurfaceRecreated(new_s) => {
            if new_s.eq(old_surf) || !vk.device_state.is_surface_attached(new_s) { return 11; }
        }
        _ => { return 12; }
    };

    // 3. VK_ERROR_DEVICE_LOST retires all active leases & in-flight tickets immediately!
    let _ = vk.device_state.acquire_lease(zui_gfx.ResourceKind.Pipeline);
    let tid = vk.device_state.begin_frame_ticket(
        host.driver.root, host.driver.surface, host.driver.env.rev, zui_abi.OutputSeq { seq: 1u64 }
    ) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 13; }
    };
    let _ = vk.device_state.submit_ticket(tid);

    let lost_act = vk.handle_vk_result(host.driver~, zlinux.vk_error_device_lost(), 1280.0, 720.0, 1.25);
    lost_act match {
        zlinux.VkResultAction.DeviceLostRetired(n) => {
            if n != 2 { return 14; }
        }
        _ => { return 15; }
    };
    if vk.device_state.alive || host.driver.device_ready { return 16; }
    if vk.device_state.count_tickets_in_state(zui_gfx.TicketState.DeviceLost) != 1 { return 17; }
    return 0;
}

pub fn test_vulkan_rejects_invalid_plan_and_ime_surface_detach_resilience() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 800.0, 600.0, 1.0, probe);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);

    // 1. VulkanBackend MUST reject invalid RenderPlan (HUD overlay with DiscardPrevious) before recording.
    var bad_plan = zui_gfx.RenderPlan.new();
    var desc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0),
        zui_abi.RectI.new(0, 0, 800, 600)
    );
    var bad_att = zui_gfx.AttachmentAccess.preserved_hud_target(1u64, zui_gfx.PixelFormat.Bgra8UnormSrgb);
    bad_att.load_op = zui_gfx.AttachmentLoadOp.DiscardPrevious;
    bad_att.full_coverage_proven = true;
    desc.color_attachments.push(bad_att);
    let _ = bad_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    vk.compile_render_plan(bad_plan^) match {
        .ok(_) => { return 1; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DiscardPreviousOnPreservedScene(_) => {}
                _ => { return 2; }
            };
        }
    };
    if vk.compiled_pass_count != 0 { return 3; }

    // 2. Wayland IME: delete_surrounding_text + commit_string in one done(serial),
    //    plus detach_surface invalidates cursor geometry WITHOUT revoking valid TextSession (§6.5)!
    let sid = host.driver.mint_text_session_id(2u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 2u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, binding, "hello!", 1u64, false);
    session.update_caret_geometry(zui_abi.RectF.new(60.0, 10.0, 2.0, 16.0), host.driver.env.rev);
    host.text_input.enter(sid);

    // Delete trailing '!' (1 byte before caret) and commit " world".
    host.text_input.on_delete_surrounding_text(1, 0);
    host.text_input.on_commit_string(" world");
    let st = host.text_input.on_done(10u32, session~);
    let st_ok = st match { zui_host.EditStatus.Accepted => { true } _ => { false } };
    if !st_ok || !bytes_eq(session.committed_bytes(), "hello world") { return 4; }

    // Surface detach invalidates caret geometry and blocks wl_shm present, but TextSession stays active!
    host.driver.detach_surface();
    session.on_surface_detached();
    let g_after = host.text_input.sync_cursor_rectangle(session^, host.driver.env.rev);
    let is_pending = g_after.status match { zui_host.GeometryStatus.LayoutPending => { true } _ => { false } };
    if !is_pending || host.text_input.cursor_rect_valid || !session.active { return 5; }

    var surf = zui_2d.SoftwareSurface.new(16, 16, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    host.present_software(surf^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 6; }
    };

    // 3. Clipboard write without valid gesture -> DeniedNoGesture, offer_id == 0.
    let (denied_rcpt, denied_oid) = host.clipboard.request_clipboard_write(
        host.driver~, zui_abi.GestureToken.none(), 1u64, 1u32, 1u64, "nope"
    );
    let denied_ok = denied_rcpt.status match { zui_host.ServiceStatus.DeniedNoGesture => { true } _ => { false } };
    if !denied_ok || denied_oid != 0u64 { return 7; }
    return 0;
}

fn intent_eq(a: zui_abi.KeyIntent, b: zui_abi.KeyIntent) -> bool {
    let ta: u32 = a match {
        zui_abi.KeyIntent.None => { 0u32 }
        zui_abi.KeyIntent.Find => { 1u32 }
        zui_abi.KeyIntent.Copy => { 2u32 }
        zui_abi.KeyIntent.Cut => { 3u32 }
        zui_abi.KeyIntent.Paste => { 4u32 }
        zui_abi.KeyIntent.SelectAll => { 5u32 }
        zui_abi.KeyIntent.Undo => { 6u32 }
        zui_abi.KeyIntent.Redo => { 7u32 }
        zui_abi.KeyIntent.Confirm => { 8u32 }
        zui_abi.KeyIntent.Cancel => { 9u32 }
        zui_abi.KeyIntent.TabNext => { 10u32 }
        zui_abi.KeyIntent.TabPrev => { 11u32 }
        zui_abi.KeyIntent.ArrowUp => { 12u32 }
        zui_abi.KeyIntent.ArrowDown => { 13u32 }
        zui_abi.KeyIntent.ArrowLeft => { 14u32 }
        zui_abi.KeyIntent.ArrowRight => { 15u32 }
        zui_abi.KeyIntent.PageUp => { 16u32 }
        zui_abi.KeyIntent.PageDown => { 17u32 }
        zui_abi.KeyIntent.Home => { 18u32 }
        zui_abi.KeyIntent.End => { 19u32 }
        zui_abi.KeyIntent.Backspace => { 20u32 }
        zui_abi.KeyIntent.Delete => { 21u32 }
        zui_abi.KeyIntent.Space => { 22u32 }
    };
    let tb: u32 = b match {
        zui_abi.KeyIntent.None => { 0u32 }
        zui_abi.KeyIntent.Find => { 1u32 }
        zui_abi.KeyIntent.Copy => { 2u32 }
        zui_abi.KeyIntent.Cut => { 3u32 }
        zui_abi.KeyIntent.Paste => { 4u32 }
        zui_abi.KeyIntent.SelectAll => { 5u32 }
        zui_abi.KeyIntent.Undo => { 6u32 }
        zui_abi.KeyIntent.Redo => { 7u32 }
        zui_abi.KeyIntent.Confirm => { 8u32 }
        zui_abi.KeyIntent.Cancel => { 9u32 }
        zui_abi.KeyIntent.TabNext => { 10u32 }
        zui_abi.KeyIntent.TabPrev => { 11u32 }
        zui_abi.KeyIntent.ArrowUp => { 12u32 }
        zui_abi.KeyIntent.ArrowDown => { 13u32 }
        zui_abi.KeyIntent.ArrowLeft => { 14u32 }
        zui_abi.KeyIntent.ArrowRight => { 15u32 }
        zui_abi.KeyIntent.PageUp => { 16u32 }
        zui_abi.KeyIntent.PageDown => { 17u32 }
        zui_abi.KeyIntent.Home => { 18u32 }
        zui_abi.KeyIntent.End => { 19u32 }
        zui_abi.KeyIntent.Backspace => { 20u32 }
        zui_abi.KeyIntent.Delete => { 21u32 }
        zui_abi.KeyIntent.Space => { 22u32 }
    };
    return ta == tb;
}

pub fn test_x11_runtime_probe_and_live_window_if_display_present() -> i32 {
    // 1. Verify libX11.so.6 loads cleanly on this Linux host (both standalone and aggregated probes).
    let probe = zlinux.probe_x11_runtime();
    if !probe.x11_lib_loaded { return 1; }
    let linux_probe = zlinux.probe_linux_runtime();
    if !linux_probe.x11_lib_loaded { return 2; }
    if linux_probe.x11_display_available != probe.x11_display_available { return 3; }

    // 2. Verify X11 KeySym -> zui_abi.KeyIntent translation (navigation, editing, Ctrl+F).
    let no_mod = zui_abi.Modifiers.none();
    let shift_mod = zui_abi.Modifiers.new(true, false, false, false);
    let ctrl_mod = zui_abi.Modifiers.new(false, true, false, false);
    if !intent_eq(zlinux.x11_keysym_to_intent(65293u64, no_mod), zui_abi.KeyIntent.Confirm) { return 4; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65307u64, no_mod), zui_abi.KeyIntent.Cancel) { return 5; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65289u64, no_mod), zui_abi.KeyIntent.TabNext) { return 6; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65289u64, shift_mod), zui_abi.KeyIntent.TabPrev) { return 7; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65288u64, no_mod), zui_abi.KeyIntent.Backspace) { return 8; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65362u64, no_mod), zui_abi.KeyIntent.ArrowUp) { return 9; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65364u64, no_mod), zui_abi.KeyIntent.ArrowDown) { return 10; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65361u64, no_mod), zui_abi.KeyIntent.ArrowLeft) { return 11; }
    if !intent_eq(zlinux.x11_keysym_to_intent(65363u64, no_mod), zui_abi.KeyIntent.ArrowRight) { return 12; }
    if !intent_eq(zlinux.x11_keysym_to_intent(32u64, no_mod), zui_abi.KeyIntent.Space) { return 13; }
    if !intent_eq(zlinux.x11_keysym_to_intent(102u64, ctrl_mod), zui_abi.KeyIntent.Find) { return 14; }

    // 3. Headless path: when DISPLAY is unset/unavailable, open() MUST return None cleanly without crashing.
    if !probe.x11_display_available {
        zlinux.X11LiveWindow.open("ZUI Headless Check", 320, 240) match {
            Option.None() => { return 0; }
            Option.Some(_) => { return 15; }
        };
    }

    // 4. Live X11 path (e.g. under Xvfb :99 or desktop X11): open real OS window,
    //    present real zui_2d SoftwareSurface via XPutImage, pump poll_event, and close cleanly!
    var win = zlinux.X11LiveWindow.open("ZUI Live X11 Window — 真实窗口", 320, 240) match {
        Option.Some(w) => { w }
        Option.None() => { return 16; }
    };
    if !win.is_open || win.window_id() == 0u64 { return 17; }
    if win.connection_fd() < 0 { return 26; }
    if win.width != 320 || win.height != 240 { return 18; }

    var surf = zui_2d.SoftwareSurface.new(320, 240, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(18u8, 22u8, 30u8)));
    var dl = zui_2d.DrawList.new();
    let accent = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(72u8, 160u8, 255u8));
    dl.fill_rect(zui_abi.RectF.new(16.0, 16.0, 288.0, 48.0), zui_abi.CornerRadiiF.all(6.0), accent);
    surf.rasterize(dl^);

    if !win.present_surface(surf^) { return 19; }
    if !win.present_surface(surf^) { return 20; }
    if win.presented_frames != 2 { return 21; }

    win.sync();
    let _ = win.wait_for_event(0);
    var drained: i64 = 0;
    var saw_expose = false;
    while drained < 32 {
        let ev = win.poll_event(1u64, u64(drained + 1));
        let done = ev match {
            zlinux.X11OsEvent.None => { true }
            zlinux.X11OsEvent.Expose => { saw_expose = true; false }
            _ => { false }
        };
        if done { break; }
        drained += 1;
    }
    // Under Xvfb/X11, mapping the window should deliver at least one Expose event.
    if !saw_expose { return 22; }
    // Once queue is drained, kernel poll() with short 5ms timeout should sleep and return false cleanly.
    if win.wait_for_event(5) { return 29; }

    // Explicit close + idempotent second close + Drop safety.
    win.close();
    if win.is_open { return 23; }
    if win.connection_fd() != -1 { return 27; }
    if win.wait_for_event(0) { return 28; }
    if win.present_surface(surf^) { return 24; }
    let after_close = win.poll_event(1u64, 99u64) match {
        zlinux.X11OsEvent.None => { true }
        _ => { false }
    };
    if !after_close { return 25; }
    win.close();
    return 0;
}

pub fn test_x11_pointer_tracker_seq_gen_and_focus_out_cancel() -> i32 {
    var tr = zlinux.X11PointerTracker.new();
    let no_mod = zui_abi.Modifiers.none();

    // Hover motion before any press uses seq_gen == 0.
    let hover = tr.on_motion(10.0, 20.0, 1u64, 100u64, 0u32, no_mod);
    if hover.seq_gen != 0u64 || tr.is_down { return 1; }
    let hover_is_move = hover.phase match { zui_abi.PointerPhase.Move => { true } _ => { false } };
    if !hover_is_move { return 2; }

    // Gesture #1: Down -> Move -> Up MUST share identical seq_gen == 1.
    let d1 = tr.on_button_down(50.0, 60.0, 1u64, 200u64, 1u32, no_mod);
    let m1 = tr.on_motion(55.0, 65.0, 1u64, 300u64, 1u32, no_mod);
    let u1 = tr.on_button_up(60.0, 70.0, 1u64, 400u64, 0u32, no_mod);
    let d1_ok = d1.phase match { zui_abi.PointerPhase.Down => { true } _ => { false } };
    let m1_ok = m1.phase match { zui_abi.PointerPhase.Move => { true } _ => { false } };
    let u1_ok = u1.phase match { zui_abi.PointerPhase.Up => { true } _ => { false } };
    if !d1_ok || !m1_ok || !u1_ok { return 3; }
    if d1.seq_gen != 1u64 || m1.seq_gen != 1u64 || u1.seq_gen != 1u64 { return 4; }
    if tr.is_down { return 5; }

    // Gesture #2: Down -> Up MUST share identical seq_gen == 2.
    let d2 = tr.on_button_down(80.0, 90.0, 1u64, 500u64, 1u32, no_mod);
    let u2 = tr.on_button_up(82.0, 92.0, 1u64, 600u64, 0u32, no_mod);
    if d2.seq_gen != 2u64 || u2.seq_gen != 2u64 || tr.is_down { return 6; }

    // Gesture #3: Down -> FocusOut MUST emit Some(PointerPhase.Cancel) with seq_gen == 3 and reset is_down.
    let d3 = tr.on_button_down(120.0, 140.0, 2u64, 700u64, 1u32, no_mod);
    if d3.seq_gen != 3u64 || !tr.is_down { return 7; }

    tr.on_focus_out(2u64, 800u64) match {
        Option.None() => { return 8; }
        Option.Some(cancel_pe) => {
            let is_cancel = cancel_pe.phase match { zui_abi.PointerPhase.Cancel => { true } _ => { false } };
            if !is_cancel { return 9; }
            if cancel_pe.seq_gen != 3u64 { return 10; }
            if cancel_pe.pos.x != 120.0 || cancel_pe.pos.y != 140.0 { return 11; }
            if cancel_pe.button_bits != 0u32 { return 12; }
        }
    };
    if tr.is_down { return 13; }

    // Subsequent FocusOut while not down MUST return None.
    tr.on_focus_out(2u64, 900u64) match {
        Option.None() => {}
        Option.Some(_) => { return 14; }
    };
    return 0;
}

pub fn test_x11_keysym_to_utf8_ascii_cjk_and_shortcuts() -> i32 {
    let no_mod = zui_abi.Modifiers.none();
    let ctrl_mod = zui_abi.Modifiers.new(false, true, false, false);
    let alt_mod = zui_abi.Modifiers.new(false, false, true, false);
    let meta_mod = zui_abi.Modifiers.new(false, false, false, true);

    // Printable ASCII digits '1'..'5' and '/'.
    let b1 = zlinux.x11_keysym_to_utf8(49u64, no_mod);
    let b2 = zlinux.x11_keysym_to_utf8(50u64, no_mod);
    let b3 = zlinux.x11_keysym_to_utf8(51u64, no_mod);
    let b4 = zlinux.x11_keysym_to_utf8(52u64, no_mod);
    let b5 = zlinux.x11_keysym_to_utf8(53u64, no_mod);
    let bslash = zlinux.x11_keysym_to_utf8(47u64, no_mod);
    if !bytes_eq(b1.as_slice(), "1") { return 1; }
    if !bytes_eq(b2.as_slice(), "2") { return 2; }
    if !bytes_eq(b3.as_slice(), "3") { return 3; }
    if !bytes_eq(b4.as_slice(), "4") { return 4; }
    if !bytes_eq(b5.as_slice(), "5") { return 5; }
    if !bytes_eq(bslash.as_slice(), "/") { return 6; }

    // Keypad digit XK_KP_7 (0xffb7 = 65463) and Latin-1 'é' (0x00e9 = 233).
    let bkp7 = zlinux.x11_keysym_to_utf8(65463u64, no_mod);
    if !bytes_eq(bkp7.as_slice(), "7") { return 7; }
    let be = zlinux.x11_keysym_to_utf8(233u64, no_mod);
    if !bytes_eq(be.as_slice(), "é") { return 8; }

    // CJK Unicode keysyms: 0x01008f93 -> "输", 0x01005165 -> "入", 0x01006cd5 -> "法".
    let c1 = zlinux.x11_keysym_to_utf8(16813971u64, no_mod);
    let c2 = zlinux.x11_keysym_to_utf8(16798053u64, no_mod);
    let c3 = zlinux.x11_keysym_to_utf8(16805077u64, no_mod);
    if !bytes_eq(c1.as_slice(), "输") { return 9; }
    if !bytes_eq(c2.as_slice(), "入") { return 10; }
    if !bytes_eq(c3.as_slice(), "法") { return 11; }

    // 4-byte Unicode keysym: 0x0101f600 (16905728) -> U+1F600 (F0 9F 98 80).
    let emoji = zlinux.x11_keysym_to_utf8(16905728u64, no_mod);
    let es = emoji.as_slice();
    if es.len() != 4 || es[0] != 240u8 || es[1] != 159u8 || es[2] != 152u8 || es[3] != 128u8 { return 12; }

    // Invalid UTF-16 surrogate (0x0100d800 = 16832512) and > 0x10ffff (0x01110000 = 17891328) -> empty.
    if zlinux.x11_keysym_to_utf8(16832512u64, no_mod).len() != 0 { return 13; }
    if zlinux.x11_keysym_to_utf8(17891328u64, no_mod).len() != 0 { return 14; }

    // Shortcuts (Ctrl+F, Alt+A, Meta+C) MUST produce empty UTF-8 bytes!
    if zlinux.x11_keysym_to_utf8(102u64, ctrl_mod).len() != 0 { return 15; }
    if zlinux.x11_keysym_to_utf8(97u64, alt_mod).len() != 0 { return 16; }
    if zlinux.x11_keysym_to_utf8(99u64, meta_mod).len() != 0 { return 17; }
    return 0;
}

pub fn test_monotonic_clock_nonzero_and_non_decreasing() -> i32 {
    let t1 = zlinux.monotonic_now_ns();
    if t1 == 0u64 { return 1; }
    let t2 = zlinux.monotonic_now_ns();
    if t2 < t1 { return 2; }
    var acc: u64 = 0u64;
    var i: i64 = 0;
    while i < 1000 {
        acc = acc +% zlinux.monotonic_now_ns();
        i += 1;
    }
    let t3 = zlinux.monotonic_now_ns();
    if t3 < t2 || acc == 0u64 { return 3; }
    return 0;
}

pub fn test_vulkan_checked_rejects_stale_surface_and_device_lost() -> i32 {
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    let surf1 = host.driver.surface;
    vk.device_state.attach_surface(surf1);

    var dl = zui_2d.DrawList.new();
    let fg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(80u8, 160u8, 240u8));
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), zui_abi.CornerRadiiF.zero(), fg);
    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    let opts_ok = zui_gfx.PrepareOptions.standalone_window(
        host.driver.root,
        surf1,
        dev,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    let frame_ok = zui_gfx.prepare_frame(dl^, uploads.as_slice(), opts_ok);

    // 1. Live attached surface + matching device -> Accepted!
    let r_ok = vk.submit_prepared_frame_outcome(frame_ok^);
    if !r_ok.is_accepted() { return 1; }
    if !host.driver.on_present_result(r_ok) { return 2; }
    if host.driver.dirty_paint { return 3; }

    // 2. Detach surf1 -> stale pre-detach PreparedFrame MUST be rejected with StaleSurface!
    let _ = vk.device_state.detach_surface(surf1);
    vk.compile_prepared_frame(frame_ok^) match {
        .ok(_) => { return 4; }
        .err(e) => {
            e match {
                zlinux.VkFrameCompileError.StaleSurface => {}
                _ => { return 5; }
            };
        }
    };
    let r_stale = vk.submit_prepared_frame_outcome(frame_ok^);
    if !r_stale.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 6; }
    // Feeding rejected receipt into HostDriver MUST preserve dirty_paint!
    if host.driver.on_present_result(r_stale) { return 7; }
    if !host.driver.dirty_paint { return 8; }

    // 3. Wrong DeviceId -> DeviceMismatch / RejectedDeviceLost!
    vk.device_state.attach_surface(surf1);
    let wrong_dev = zui_abi.DeviceId.new(1u64, 99u64);
    let opts_wrong_dev = zui_gfx.PrepareOptions.standalone_window(
        host.driver.root,
        surf1,
        wrong_dev,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    let frame_wrong_dev = zui_gfx.prepare_frame(dl^, uploads.as_slice(), opts_wrong_dev);
    vk.compile_prepared_frame(frame_wrong_dev^) match {
        .ok(_) => { return 9; }
        .err(e) => {
            e match {
                zlinux.VkFrameCompileError.DeviceMismatch => {}
                _ => { return 10; }
            };
        }
    };

    // 4. After VK_ERROR_DEVICE_LOST, both compile_prepared_frame and compile_render_plan reject!
    let _ = vk.handle_vk_result(host.driver~, zlinux.vk_error_device_lost(), 640.0, 480.0, 1.0);
    let r_lost = vk.submit_prepared_frame_outcome(frame_ok^);
    if !r_lost.eq(zui_host.PresentOutcome.RejectedDeviceLost) { return 11; }
    vk.compile_render_plan(frame_ok.passes^) match {
        .ok(_) => { return 12; }
        .err(_) => {}
    };
    return 0;
}

pub fn test_x11_present_surface_checked_and_wait_for_event_deadline() -> i32 {
    let probe = zlinux.probe_x11_runtime();
    if !probe.x11_display_available {
        // Without DISPLAY, verify headless monotonic clock + WlShm stale receipt path still hold.
        let t0 = zlinux.monotonic_now_ns();
        if t0 == 0u64 { return 1; }
        let lp = zlinux.probe_linux_runtime();
        var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 100.0, 100.0, 1.0, lp);
        host.driver.mark_frame_presented();
        host.driver.detach_surface();
        var surf = zui_2d.SoftwareSurface.new(16, 16, 1.0, zui_abi.SurfaceId.new(1u64, 99u64));
        host.present_software(surf^, zui_abi.RectI.zero()) match {
            Option.None() => {}
            Option.Some(_) => { return 2; }
        };
        if host.driver.late_present_receipts < 1u64 || host.shm.presented_frames != 0 { return 3; }
        return 0;
    }

    var win = zlinux.X11LiveWindow.open("ZUI Present & Deadline Test", 256, 192) match {
        Option.Some(w) => { w }
        Option.None() => { return 4; }
    };

    var surf = zui_2d.SoftwareSurface.new(256, 192, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(24u8, 32u8, 48u8)));

    // 1. Live open X11 window -> present_surface_checked returns Accepted!
    let ok_rcpt = win.present_surface_checked(surf^);
    if !ok_rcpt.eq(zui_host.PresentOutcome.Accepted) { return 5; }
    if win.presented_frames != 1 { return 6; }

    // Drain initial Expose/Map events so socket is quiescent.
    win.sync();
    var drained: i64 = 0;
    while drained < 64 {
        let ev = win.poll_next_event(1u64);
        let done = ev match { zlinux.X11OsEvent.None => true, _ => false };
        if done { break; }
        drained += 1;
    }

    // 2. Due/past deadline (earliest_deadline_ns <= now_ns) MUST return immediately (non-blocking)!
    let t_due_start = zlinux.monotonic_now_ns();
    let got_due = win.wait_for_event_deadline(t_due_start, t_due_start - 1000000u64, 500);
    let t_due_end = zlinux.monotonic_now_ns();
    if got_due { return 7; }
    // Must not have slept anywhere near max_wait_ms (500ms); allow generous 100ms CI margin.
    if (t_due_end - t_due_start) >= 100000000u64 { return 8; }

    // 3. Future deadline (+10ms) with max_wait_ms=100 sleeps cleanly via kernel poll() and wakes on time.
    let t_fut_start = zlinux.monotonic_now_ns();
    let got_fut = win.wait_for_event_deadline(t_fut_start, t_fut_start + 10000000u64, 100);
    let t_fut_end = zlinux.monotonic_now_ns();
    if got_fut { return 9; }
    if (t_fut_end - t_fut_start) < 5000000u64 { return 10; }
    if (t_fut_end - t_fut_start) >= 200000000u64 { return 11; }

    // 4. Unarmed deadline (0) delegates directly to poll(max_wait_ms).
    if win.wait_for_event_deadline(t_fut_end, 0u64, 5) { return 12; }

    // 5. Closed window -> present_surface_checked MUST return RejectedStaleSurface!
    win.close();
    let stale_rcpt = win.present_surface_checked(surf^);
    if !stale_rcpt.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 13; }
    if win.presented_frames != 1 { return 14; }
    if win.wait_for_event_deadline(t_fut_end, t_fut_end + 10000000u64, 50) { return 15; }
    return 0;
}

pub fn test_old_frame_never_wipes_new_layout_on_configure_counterexample() -> i32 {
    // Reproduces GPT-6 Round-4 P1 exact counterexample:
    // Prepare 640x480 rev-1 frame -> xdg_toplevel_configure(900, 600) on SAME surface ->
    // submitting old rev-1 frame MUST return RejectedStaleEnv and preserve all new dirty flags!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let dev = host.driver.device;
    let surf_id = host.driver.surface;
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    vk.device_state.attach_surface(surf_id);

    var dl_old = zui_2d.DrawList.new();
    let c_old = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 80u8, 120u8));
    dl_old.fill_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), zui_abi.CornerRadiiF.zero(), c_old);
    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 1. Prepare 640x480 frame at env_rev == 1 on surface.
    let opts_rev1 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        host.driver.env.rev,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    let old_frame = zui_gfx.prepare_frame(dl_old^, uploads.as_slice(), opts_rev1);
    if old_frame.env_rev != 1u64 || old_frame.passes.env_rev != 1u64 { return 1; }

    // 2. On the SAME surface, compositor delivers xdg_toplevel.configure(900, 600).
    host.on_xdg_toplevel_configure(900.0, 600.0);
    if !host.driver.surface.eq(surf_id) { return 2; }
    if host.driver.env.rev != 2u64 { return 3; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 4; }
    if host.driver.layout_dirty_rev != 2u64 || host.driver.paint_dirty_rev != 2u64 { return 5; }

    // 3. Submit old rev-1 frame via driver-coupled submit -> MUST return RejectedStaleEnv
    //    and preserve dirty_layout, dirty_paint, pending_wake, and increment late_present_receipts!
    let stale_out = vk.submit_prepared_frame_for_driver(host.driver~, old_frame^, 1u64, 1u64);
    if !stale_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 6; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 7; }
    if host.driver.late_present_receipts < 1u64 { return 8; }

    // 4. Direct Vulkan compile & outcome helper also enforce min_env_rev == 2 (StaleEnvRev / RejectedStaleEnv).
    if vk.min_env_rev != 2u64 { return 9; }
    vk.compile_prepared_frame(old_frame^) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                zlinux.VkFrameCompileError.StaleEnvRev => {}
                _ => { return 11; }
            };
        }
    };
    let direct_stale = vk.submit_prepared_frame_outcome(old_frame^);
    if !direct_stale.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 12; }

    // 5. WlShmPresenter.present_software_surface_checked also rejects stale env_rev == 1 while preserving dirty flags!
    var sw_old = zui_2d.SoftwareSurface.new(64, 48, 1.0, surf_id);
    host.shm.present_software_surface_checked(
        host.driver~, sw_old^, zui_abi.RectI.zero(), 1u64, 1u64, 1u64, 1u64
    ) match {
        Option.None() => {}
        Option.Some(_) => { return 13; }
    };
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 14; }
    if host.driver.late_present_receipts < 2u64 { return 15; }

    // 6. Prepare fresh 900x600 rev-2 frame with current layout_dirty_rev / paint_dirty_rev ->
    //    MUST return Accepted AND clear all 3 dirty flags!
    var dl_new = zui_2d.DrawList.new();
    let c_new = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(80u8, 160u8, 220u8));
    dl_new.fill_rect(zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0), zui_abi.CornerRadiiF.zero(), c_new);
    var opts_rev2 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        host.driver.env.rev,
        zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0),
        1.0
    );
    opts_rev2.output_seq = zui_abi.OutputSeq { seq: 2u64 };
    let fresh_frame = zui_gfx.prepare_frame(dl_new^, uploads.as_slice(), opts_rev2);

    let cov_layout = host.driver.layout_dirty_rev;
    let cov_paint = host.driver.paint_dirty_rev;
    let fresh_out = vk.submit_prepared_frame_for_driver(host.driver~, fresh_frame^, cov_layout, cov_paint);
    if !fresh_out.eq(zui_host.PresentOutcome.Accepted) { return 16; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 17; }
    if host.driver.last_presented_env_rev != 2u64 || host.driver.last_presented_output_seq != 2u64 { return 18; }

    // 7. Same-env partial coverage: mark_layout_dirty bumps revs to 3; submitting a monotonic
    //    rev-2 frame (output_seq == 3) that only covered rev 2 MUST NOT clear newer dirty flags!
    host.driver.mark_layout_dirty();
    if host.driver.layout_dirty_rev != 3u64 || host.driver.paint_dirty_rev != 3u64 { return 19; }
    var opts_seq3 = opts_rev2;
    opts_seq3.output_seq = zui_abi.OutputSeq { seq: 3u64 };
    let partial_frame = zui_gfx.prepare_frame(dl_new^, uploads.as_slice(), opts_seq3);
    let partial_out = vk.submit_prepared_frame_for_driver(host.driver~, partial_frame^, 2u64, 2u64);
    if !partial_out.eq(zui_host.PresentOutcome.Accepted) { return 20; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 21; }

    // Submitting a monotonic rev-2 frame (output_seq == 4) with full rev 3 coverage clears all 3 dirty flags cleanly.
    var opts_seq4 = opts_rev2;
    opts_seq4.output_seq = zui_abi.OutputSeq { seq: 4u64 };
    let full_frame = zui_gfx.prepare_frame(dl_new^, uploads.as_slice(), opts_seq4);
    let cov_layout3 = host.driver.layout_dirty_rev;
    let cov_paint3 = host.driver.paint_dirty_rev;
    let full_out = vk.submit_prepared_frame_for_driver(
        host.driver~, full_frame^, cov_layout3, cov_paint3
    );
    if !full_out.eq(zui_host.PresentOutcome.Accepted) { return 22; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 23; }
    return 0;
}

pub fn test_r6_unified_acceptance_old_and_new_vulkan_entries_after_configure() -> i32 {
    // Proves Round-5 counterexample is fixed:
    // After xdg_toplevel_configure(900, 600) (rev 2) + vk.on_env_changed(2),
    // calling the OLD entry `submit_prepared_frame_outcome` FIRST rejects rev 1
    // identically to `prepare_and_queue_present` and `submit_prepared_frame_for_driver`!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let dev = host.driver.device;
    let surf_id = host.driver.surface;
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    vk.device_state.attach_surface(surf_id);

    var dl_old = zui_2d.DrawList.new();
    let c_old = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(30u8, 60u8, 90u8));
    dl_old.fill_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), zui_abi.CornerRadiiF.zero(), c_old);
    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    let opts_rev1 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        host.driver.env.rev,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    let rev1_frame = zui_gfx.prepare_frame(dl_old^, uploads.as_slice(), opts_rev1);
    if rev1_frame.env_rev != 1u64 || rev1_frame.passes.env_rev != 1u64 { return 1; }

    // Configure to 900x600 (rev 2) and notify Vulkan backend of rev 2.
    host.on_xdg_toplevel_configure(900.0, 600.0);
    vk.on_env_changed(host.driver.env.rev);
    if host.driver.env.rev != 2u64 || vk.min_env_rev != 2u64 { return 2; }

    // 1. Call OLD entry `submit_prepared_frame_outcome` FIRST -> MUST reject rev 1 with RejectedStaleEnv
    //    WITHOUT compiling passes or completing GPU tickets!
    let old_entry_out = vk.submit_prepared_frame_outcome(rev1_frame^);
    if !old_entry_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 3; }
    if vk.compiled_pass_count != 0 || vk.device_state.total_completed_tickets != 0u64 { return 4; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 5; }

    // 2. Direct `compile_prepared_frame` MUST also reject with StaleEnvRev.
    vk.compile_prepared_frame(rev1_frame^) match {
        .ok(_) => { return 6; }
        .err(e) => {
            e match {
                zlinux.VkFrameCompileError.StaleEnvRev => {}
                _ => { return 7; }
            };
        }
    };
    if vk.compiled_pass_count != 0 { return 8; }

    // 3. New `prepare_and_queue_present` MUST reject rev 1 BEFORE compiling or queuing a GPU ticket!
    let (q_stale_out, q_stale_pending) = vk.prepare_and_queue_present(host.driver^, rev1_frame^, 1u64, 1u64);
    if !q_stale_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 9; }
    if q_stale_pending.valid || q_stale_pending.ticket_id != 0u64 || q_stale_pending.compiled_passes != 0 {
        return 10;
    }
    if vk.compiled_pass_count != 0 { return 11; }

    // 4. `submit_prepared_frame_for_driver` MUST also reject rev 1 and preserve rev-2 dirty flags!
    let drv_stale_out = vk.submit_prepared_frame_for_driver(host.driver~, rev1_frame^, 1u64, 1u64);
    if !drv_stale_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 12; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 13; }
    if host.driver.late_present_receipts < 1u64 { return 14; }
    if vk.compiled_pass_count != 0 { return 15; }

    // 5. Mismatched-size frame tagged with env_rev == 2 (640x480 instead of 900x600) MUST ALSO
    //    be rejected by `prepare_and_queue_present` via `PresentCandidate` BEFORE compiling!
    var opts_bad_size = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        2u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    opts_bad_size.output_seq = zui_abi.OutputSeq { seq: 2u64 };
    let bad_size_frame = zui_gfx.prepare_frame(dl_old^, uploads.as_slice(), opts_bad_size);
    let (bad_sz_out, bad_sz_pending) = vk.prepare_and_queue_present(
        host.driver^, bad_size_frame^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !bad_sz_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 16; }
    if bad_sz_pending.valid || vk.compiled_pass_count != 0 { return 17; }
    return 0;
}

pub fn test_r6_compile_queue_separated_from_swapchain_complete_and_out_of_order() -> i32 {
    // Proves:
    // 1. Compile & queue readiness (`prepare_and_queue_present`) NEVER clears dirty flags!
    //    ONLY `complete_present(..., PresentOutcome.Accepted)` clears them.
    // 2. Out-of-order receipts (seq 12 accepted then seq 11 accepted) never regress
    //    `last_presented_output_seq` or disturb clean state.
    // 3. Late rev-1 rejection (and late rev-1 backpressure) after rev 2 is clean never re-dirties rev 2!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let dev = host.driver.device;
    let surf_id = host.driver.surface;
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    vk.device_state.attach_surface(surf_id);

    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    var dl_rev1 = zui_2d.DrawList.new();
    let c1 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(50u8, 90u8, 130u8));
    dl_rev1.fill_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), zui_abi.CornerRadiiF.zero(), c1);

    // Queue an in-flight rev-1 frame BEFORE resize.
    var opts_rev1 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        1u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    opts_rev1.output_seq = zui_abi.OutputSeq { seq: 1u64 };
    let frame_rev1 = zui_gfx.prepare_frame(dl_rev1^, uploads.as_slice(), opts_rev1);
    let (q1_out, pending_rev1) = vk.prepare_and_queue_present(
        host.driver^, frame_rev1^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !q1_out.is_accepted() || !pending_rev1.valid || pending_rev1.ticket_id == 0u64 { return 1; }
    // Compile & queue alone MUST NOT clear dirty_layout / dirty_paint / pending_wake!
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 2; }
    if host.driver.last_presented_output_seq != 0u64 { return 3; }

    // Also capture a second rev-1 candidate to test late backpressure isolation later.
    let cand_rev1_bp = zui_host.PresentCandidate.capture(host.driver^, 2u64);

    // Configure to 900x600 (rev 2).
    host.on_xdg_toplevel_configure(900.0, 600.0);
    vk.on_env_changed(host.driver.env.rev);
    if host.driver.env.rev != 2u64 { return 4; }

    var dl_rev2 = zui_2d.DrawList.new();
    let c2 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(90u8, 170u8, 240u8));
    dl_rev2.fill_rect(zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0), zui_abi.CornerRadiiF.zero(), c2);

    // Prepare & queue rev-2 seq 11.
    var opts_11 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        2u64,
        zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0),
        1.0
    );
    opts_11.output_seq = zui_abi.OutputSeq { seq: 11u64 };
    let frame_11 = zui_gfx.prepare_frame(dl_rev2^, uploads.as_slice(), opts_11);
    let (q11_out, pending_11) = vk.prepare_and_queue_present(
        host.driver^, frame_11^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !q11_out.is_accepted() || !pending_11.valid || pending_11.compiled_passes < 1 { return 5; }
    // Still NOT presented -> ALL dirty flags MUST remain true!
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 6; }

    // Bump paint_dirty_rev and prepare & queue rev-2 seq 12.
    host.driver.mark_paint_dirty();
    var opts_12 = opts_11;
    opts_12.output_seq = zui_abi.OutputSeq { seq: 12u64 };
    let frame_12 = zui_gfx.prepare_frame(dl_rev2^, uploads.as_slice(), opts_12);
    let (q12_out, pending_12) = vk.prepare_and_queue_present(
        host.driver^, frame_12^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !q12_out.is_accepted() || !pending_12.valid { return 7; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 8; }
    if vk.device_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 3 { return 9; }

    // Complete seq 12 FIRST -> clears dirty flags and advances watermark to 12!
    let c12_out = vk.complete_present(host.driver~, pending_12, zui_host.PresentOutcome.Accepted);
    if !c12_out.is_accepted() { return 10; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 11; }
    if host.driver.last_presented_env_rev != 2u64 || host.driver.last_presented_output_seq != 12u64 {
        return 12;
    }

    // Complete seq 11 SECOND (out of order!) -> rejected as late, NEVER regresses watermark to 11!
    let c11_out = vk.complete_present(host.driver~, pending_11, zui_host.PresentOutcome.Accepted);
    if !c11_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 13; }
    if host.driver.last_presented_output_seq != 12u64 { return 14; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 15; }
    if host.driver.late_present_receipts != 1u64 { return 16; }

    // Late rev-1 rejection arriving AFTER rev 2 is clean -> MUST NOT re-dirty rev 2!
    let late_rev1_out = vk.complete_present(host.driver~, pending_rev1, zui_host.PresentOutcome.RejectedStaleEnv);
    if !late_rev1_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 17; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 18; }
    if host.driver.last_presented_env_rev != 2u64 || host.driver.last_presented_output_seq != 12u64 {
        return 19;
    }
    if host.driver.late_present_receipts != 2u64 { return 20; }
    if vk.device_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 0 { return 21; }

    // Late rev-1 DeferredBackpressure receipt MUST ALSO never re-dirty rev 2!
    let late_bp_pending = zlinux.PendingVulkanPresent.invalid(cand_rev1_bp);
    let late_bp_out = vk.complete_present(host.driver~, late_bp_pending, zui_host.PresentOutcome.DeferredBackpressure);
    if !late_bp_out.eq(zui_host.PresentOutcome.DeferredBackpressure) { return 22; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 23; }
    if host.driver.late_present_receipts != 3u64 { return 24; }

    // Fresh rev-2 seq 13 swapchain DeferredBackpressure DOES arm dirty_paint + pending_wake cleanly!
    var opts_13 = opts_11;
    opts_13.output_seq = zui_abi.OutputSeq { seq: 13u64 };
    let frame_13 = zui_gfx.prepare_frame(dl_rev2^, uploads.as_slice(), opts_13);
    let (q13_out, pending_13) = vk.prepare_and_queue_present(
        host.driver^, frame_13^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !q13_out.is_accepted() || !pending_13.valid { return 25; }
    let bp13_out = vk.complete_present(host.driver~, pending_13, zui_host.PresentOutcome.DeferredBackpressure);
    if !bp13_out.eq(zui_host.PresentOutcome.DeferredBackpressure) { return 26; }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 27; }
    if host.driver.last_presented_output_seq != 12u64 { return 28; }
    return 0;
}

pub fn test_r6_wl_shm_unified_candidate_rejects_mismatched_size_before_packaging() -> i32 {
    // Proves `WlShmPresenter.present_software_surface` (legacy entry) and `package_software_surface`
    // both validate `PresentCandidate` against `HostDriver` BEFORE touching pixels/buffers or
    // clearing dirty_layout/dirty_paint!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let surf_id = host.driver.surface;

    // Surface rendered for old 640x480 geometry.
    var sw_old = zui_2d.SoftwareSurface.new(640, 480, 1.0, surf_id);
    sw_old.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(20u8, 40u8, 60u8)));

    // Compositor configures to 900x600 (env_rev == 2).
    host.on_xdg_toplevel_configure(900.0, 600.0);
    if host.driver.env.rev != 2u64 { return 1; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 2; }

    // 1. Legacy `present_software_surface` MUST reject stale 640x480 surface BEFORE touching pixels,
    //    flipping active_slot, incrementing presented_frames/next_frame_seq, or clearing dirty flags!
    host.shm.present_software_surface(host.driver~, sw_old^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 3; }
    };
    if host.shm.presented_frames != 0 || host.shm.active_slot != 0 || host.shm.next_frame_seq != 1u64 {
        return 4;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 5; }
    if host.driver.late_present_receipts != 1u64 { return 6; }

    // 2. Two-phase packaging on valid 900x600 surface succeeds WITHOUT clearing dirty flags or flipping slot!
    var sw_new = zui_2d.SoftwareSurface.new(900, 600, 1.0, surf_id);
    sw_new.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(80u8, 120u8, 200u8)));
    let cand_new = zui_host.PresentCandidate.capture(host.driver^, 10u64);
    let (pkg_out, maybe_pkt) = host.shm.package_software_surface(
        host.driver^, sw_new^, zui_abi.RectI.zero(), cand_new
    );
    if !pkg_out.is_accepted() { return 7; }
    let pkt = maybe_pkt match {
        Option.Some(p) => p,
        Option.None() => { return 8; }
    };
    // Packaging alone MUST NOT clear dirty flags or increment presented_frames!
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 9; }
    if host.shm.presented_frames != 0 || host.shm.active_slot != 0 { return 10; }

    // 3. Committing the packaged shm buffer confirms via on_present_receipt and clears dirty flags!
    let (commit_out, committed_opt) = host.shm.commit_packaged_surface(
        host.driver~, cand_new, pkt, zui_host.PresentOutcome.Accepted
    );
    if !commit_out.is_accepted() { return 11; }
    let committed = committed_opt match {
        Option.Some(p) => p,
        Option.None() => { return 12; }
    };
    if committed.frame_seq != 10u64 || committed.buffer_slot != 0 { return 13; }
    if host.shm.presented_frames != 1 || host.shm.active_slot != 1 { return 14; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 15; }
    if host.driver.last_presented_output_seq != 10u64 { return 16; }

    // 4. Stale mismatched-size call AFTER rev 2 is clean MUST reject without re-dirtying rev 2!
    host.shm.present_software_surface(host.driver~, sw_old^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 17; }
    };
    if host.shm.presented_frames != 1 || host.shm.active_slot != 1 { return 18; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 19; }
    if host.driver.late_present_receipts != 2u64 { return 20; }
    return 0;
}

pub fn test_r7_wl_shm_rejects_same_physical_size_dpi_stale_surface() -> i32 {
    // Round-7 DPI-invariant stale-frame test:
    // Prepare 96x72 @ 1.0 (env_rev=1, 96x72 physical px) -> change viewport to 48x36 @ 2.0
    // (env_rev=2, STILL 96x72 physical px!).
    // Both legacy `present_software_surface` AND `present_software_surface_checked` (plus
    // `package_software_surface`) MUST reject `old_surf` BEFORE packaging pixels and MUST
    // preserve `dirty_layout && dirty_paint && pending_wake`.
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 96.0, 72.0, 1.0, probe);
    let surf_id = host.driver.surface;
    if host.driver.env.rev != 1u64 { return 1; }
    if zui_abi.snap_edge(96.0, 1.0) != 96 || zui_abi.snap_edge(72.0, 1.0) != 72 { return 2; }

    var old_surf_rev1 = zui_2d.SoftwareSurface.new_for_env(96, 72, 1.0, surf_id, host.driver.env.rev);
    old_surf_rev1.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(30u8, 60u8, 90u8)));
    var old_surf_legacy = zui_2d.SoftwareSurface.new(96, 72, 1.0, surf_id);
    old_surf_legacy.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 70u8, 100u8)));

    // Transition to 48x36 @ 2.0 -> env_rev == 2, identical 96x72 physical pixel size!
    host.driver.on_viewport_changed(48.0, 36.0, 2.0);
    if host.driver.env.rev != 2u64 { return 3; }
    if zui_abi.snap_edge(host.driver.env.viewport.w, host.driver.env.scale) != 96
        || zui_abi.snap_edge(host.driver.env.viewport.h, host.driver.env.scale) != 72
    {
        return 4;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 5;
    }

    // 1. Direct `package_software_surface` MUST reject both old_surf_rev1 and old_surf_legacy
    //    even against a freshly captured rev-2 PresentCandidate, without touching HostDriver!
    let cand_rev2 = zui_host.PresentCandidate.capture(host.driver^, 1u64);
    let (pkg1_out, pkg1_opt) = host.shm.package_software_surface(
        host.driver^, old_surf_rev1^, zui_abi.RectI.zero(), cand_rev2
    );
    if !pkg1_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 6; }
    pkg1_opt match {
        Option.None() => {}
        Option.Some(_) => { return 7; }
    };

    let (pkg2_out, pkg2_opt) = host.shm.package_software_surface(
        host.driver^, old_surf_legacy^, zui_abi.RectI.zero(), cand_rev2
    );
    if !pkg2_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 8; }
    pkg2_opt match {
        Option.None() => {}
        Option.Some(_) => { return 9; }
    };

    // Wrong valid surface_id at matching 96x72 @ 2.0 MUST also be rejected before packaging!
    var wrong_surf = zui_2d.SoftwareSurface.new_for_env(
        96, 72, 2.0, zui_abi.SurfaceId.new(999u64, 1u64), host.driver.env.rev
    );
    let (pkg_wrong_out, pkg_wrong_opt) = host.shm.package_software_surface(
        host.driver^, wrong_surf^, zui_abi.RectI.zero(), cand_rev2
    );
    if !pkg_wrong_out.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 10; }
    pkg_wrong_opt match {
        Option.None() => {}
        Option.Some(_) => { return 11; }
    };

    // 2. Legacy `present_software_surface` MUST reject `old_surf_rev1` AND `old_surf_legacy`
    //    WITHOUT packaging pixels, flipping slots, or clearing dirty flags!
    host.shm.present_software_surface(host.driver~, old_surf_rev1^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 12; }
    };
    if host.shm.presented_frames != 0 || host.shm.active_slot != 0 || host.shm.next_frame_seq != 1u64 {
        return 13;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 14;
    }

    host.shm.present_software_surface(host.driver~, old_surf_legacy^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 15; }
    };
    if host.shm.presented_frames != 0 || host.shm.active_slot != 0 || host.shm.next_frame_seq != 1u64 {
        return 16;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 17;
    }

    // 3. `present_software_surface_checked` MUST reject `old_surf_rev1` both with env_rev=1
    //    and even if caller mistakenly passes env_rev=2, preserving all dirty flags!
    host.shm.present_software_surface_checked(
        host.driver~, old_surf_rev1^, zui_abi.RectI.zero(), 1u64, 1u64, 1u64, 1u64
    ) match {
        Option.None() => {}
        Option.Some(_) => { return 18; }
    };
    let cov_l = host.driver.layout_dirty_rev;
    let cov_p = host.driver.paint_dirty_rev;
    host.shm.present_software_surface_checked(
        host.driver~,
        old_surf_rev1^,
        zui_abi.RectI.zero(),
        2u64,
        1u64,
        cov_l,
        cov_p
    ) match {
        Option.None() => {}
        Option.Some(_) => { return 19; }
    };
    if host.shm.presented_frames != 0 || host.shm.active_slot != 0 || host.shm.next_frame_seq != 1u64 {
        return 20;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 21;
    }
    if host.driver.late_present_receipts != 4u64 { return 22; }

    // 4. Fresh credentialed 96x72 @ 2.0 surface prepared for env_rev == 2 presents cleanly and clears dirty flags!
    var fresh_surf = host.prepare_software_surface();
    if !fresh_surf.credential.valid || fresh_surf.width != 96 || fresh_surf.height != 72 { return 23; }
    fresh_surf.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(80u8, 160u8, 220u8)));
    let pkt = host.present_software(fresh_surf^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 23; }
    };
    if pkt.width != 96 || pkt.height != 72 || pkt.scale < 1.999 || pkt.scale > 2.001 { return 24; }
    if host.shm.presented_frames != 1 || host.shm.active_slot != 1 { return 25; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 26; }

    // 5. Late stale surface after rev 2 is clean MUST reject without re-dirtying rev 2!
    host.present_software(old_surf_rev1^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 27; }
    };
    if host.shm.presented_frames != 1 || host.shm.active_slot != 1 { return 28; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 29; }
    return 0;
}

pub fn test_r7_wayland_host_configure_syncs_vulkan_and_rejects_rev1_on_all_entries() -> i32 {
    // Round-7 host-coupled Wayland + Vulkan synchronization test:
    // Prepares rev 1 -> calls `host.on_xdg_toplevel_configure_with_vulkan(vk~, 900, 600)` ->
    // verifies BOTH standalone `vk.submit_prepared_frame_outcome(rev1)` AND host-checked
    // `host.prepare_vulkan_present(vk~, rev1, ...)` reject rev 1 with `RejectedStaleEnv`
    // and preserve all new rev-2 dirty flags!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 640.0, 480.0, 1.0, probe);
    let dev = host.driver.device;
    let surf_id = host.driver.surface;
    var vk = zlinux.VulkanBackend.new(dev, host.probe^);
    vk.device_state.attach_surface(surf_id);

    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    var dl_rev1 = zui_2d.DrawList.new();
    let c1 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(35u8, 70u8, 105u8));
    dl_rev1.fill_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), zui_abi.CornerRadiiF.zero(), c1);

    let opts_rev1 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        host.driver.env.rev,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        1.0
    );
    let rev1_frame = zui_gfx.prepare_frame(dl_rev1^, uploads.as_slice(), opts_rev1);
    if rev1_frame.env_rev != 1u64 || rev1_frame.passes.env_rev != 1u64 { return 1; }

    // Single host-coupled configure call synchronizes BOTH HostDriver AND VulkanBackend!
    host.on_xdg_toplevel_configure_with_vulkan(vk~, 900, 600);
    if host.driver.env.rev != 2u64 || vk.min_env_rev != 2u64 { return 2; }
    if host.driver.env.viewport.w != 900.0 || host.driver.env.viewport.h != 600.0 { return 3; }
    if host.surface_reconfigure_count != 1 { return 4; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 5;
    }

    // 1. Standalone `vk.submit_prepared_frame_outcome(rev1)` called FIRST MUST reject with
    //    `RejectedStaleEnv` without compiling passes or completing GPU tickets!
    let standalone_out = vk.submit_prepared_frame_outcome(rev1_frame^);
    if !standalone_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 6; }
    if vk.compiled_pass_count != 0 || vk.device_state.total_completed_tickets != 0u64 { return 7; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 8;
    }

    // 2. Host-coupled `host.prepare_vulkan_present(vk~, rev1, ...)` MUST ALSO reject with
    //    `RejectedStaleEnv` without compiling passes or queuing tickets, preserving dirty flags!
    let (prep_stale_out, prep_stale_pending) = host.prepare_vulkan_present(vk~, rev1_frame^, 1u64, 1u64);
    if !prep_stale_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 9; }
    if prep_stale_pending.valid || prep_stale_pending.ticket_id != 0u64 || prep_stale_pending.compiled_passes != 0 {
        return 10;
    }
    if vk.compiled_pass_count != 0 { return 11; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 12;
    }

    // 3. Delivering the rejected pending present via `host.complete_vulkan_present` records
    //    the late receipt and still preserves all rev-2 dirty flags!
    let comp_stale_out = host.complete_vulkan_present(
        vk~, prep_stale_pending, zui_host.PresentOutcome.RejectedStaleEnv
    );
    if !comp_stale_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 13; }
    if host.driver.late_present_receipts != 1u64 { return 14; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 15;
    }

    // 4. Fresh rev-2 900x600 frame through `prepare_vulkan_present` -> `complete_vulkan_present`:
    //    prepare/queue keeps dirty flags armed; complete clears them cleanly!
    var dl_rev2 = zui_2d.DrawList.new();
    let c2 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(90u8, 175u8, 235u8));
    dl_rev2.fill_rect(zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0), zui_abi.CornerRadiiF.zero(), c2);
    var opts_rev2 = zui_gfx.PrepareOptions.standalone_window_with_env(
        host.driver.root,
        surf_id,
        dev,
        host.driver.env.rev,
        zui_abi.RectF.new(0.0, 0.0, 900.0, 600.0),
        1.0
    );
    opts_rev2.output_seq = zui_abi.OutputSeq { seq: 2u64 };
    let rev2_frame = zui_gfx.prepare_frame(dl_rev2^, uploads.as_slice(), opts_rev2);

    let (prep2_out, pending_rev2) = host.prepare_vulkan_present(
        vk~, rev2_frame^, host.driver.layout_dirty_rev, host.driver.paint_dirty_rev
    );
    if !prep2_out.is_accepted() || !pending_rev2.valid || pending_rev2.ticket_id == 0u64 {
        return 16;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 17;
    }

    let comp2_out = host.complete_vulkan_present(vk~, pending_rev2, zui_host.PresentOutcome.Accepted);
    if !comp2_out.is_accepted() { return 18; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake {
        return 19;
    }
    if host.driver.last_presented_env_rev != 2u64 || host.driver.last_presented_output_seq != 2u64 {
        return 20;
    }
    return 0;
}

pub fn test_r8_prepared_frame_dirty_coverage_preserves_new_paint_dirty_on_simplified_and_checked() -> i32 {
    // Exact GPT-6 Round-7 P1 counterexample:
    // Same surface, same DPI (1.5x), same non-zero env_rev (1), same physical size (150x90).
    // 1. Prepare credentialed frame A (covers layout_rev=1, paint_rev=1).
    // 2. Call driver.mark_paint_dirty() -> paint_dirty_rev=2 while A is still in flight.
    // 3. Submit A via simplified `host.present_software` -> MUST preserve dirty_paint && pending_wake!
    // 4. Submit an uncredentialed SoftwareSurface via simplified `host.present_software` ->
    //    MUST pass 0u64 coverage and NEVER clear dirty_paint or pending_wake!
    // 5. Submit credentialed frame A2 (prepared before paint_rev=3) via checked entrypoint even if
    //    caller passes inflated covered_paint_rev=3 -> credential cap preserves dirty_paint && pending_wake!
    // 6. Prepare fresh credentialed frame B covering paint_rev=3 -> submit via `present_software` ->
    //    clears dirty_layout, dirty_paint, and pending_wake cleanly!
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 100.0, 60.0, 1.5, probe);
    if host.driver.env.rev != 1u64 { return 1; }
    if host.driver.layout_dirty_rev != 1u64 || host.driver.paint_dirty_rev != 1u64 { return 2; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 3; }

    // 1. Prepare credentialed frame A.
    var surf_a = host.prepare_software_surface();
    if !surf_a.credential.valid { return 4; }
    if surf_a.width != 150 || surf_a.height != 90 { return 5; }
    if surf_a.credential.env_rev != 1u64
        || surf_a.credential.covered_layout_rev != 1u64
        || surf_a.credential.covered_paint_rev != 1u64
    {
        return 6;
    }
    surf_a.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(30u8, 60u8, 90u8)));

    // 2. New paint mutation arrives BEFORE frame A presents (same surface, DPI, env_rev=1, size).
    host.driver.mark_paint_dirty();
    if host.driver.paint_dirty_rev != 2u64 || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 7;
    }

    // 3. Submit credentialed frame A via simplified `host.present_software`.
    let pkt_a = host.present_software(surf_a^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 8; }
    };
    if pkt_a.candidate.covered_layout_rev != 1u64 || pkt_a.candidate.covered_paint_rev != 1u64 {
        return 9;
    }
    // Layout rev 1 was covered, but paint rev 2 was NOT covered -> dirty_paint && pending_wake MUST remain true!
    if host.driver.dirty_layout { return 10; }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 11; }

    // 4. Submit an uncredentialed SoftwareSurface via simplified `host.present_software`:
    //    MUST NOT substitute commit-time paint_dirty_rev (2) or clear dirty_paint/pending_wake!
    var uncred_surf = zui_2d.SoftwareSurface.new_for_env(
        150, 90, 1.5, host.driver.surface, host.driver.env.rev
    );
    if uncred_surf.credential.valid { return 12; }
    uncred_surf.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(50u8, 80u8, 110u8)));
    let pkt_uncred = host.present_software(uncred_surf^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 13; }
    };
    if pkt_uncred.candidate.covered_layout_rev != 0u64 || pkt_uncred.candidate.covered_paint_rev != 0u64 {
        return 14;
    }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 15; }

    // 5. Prepare credentialed frame A2 (covers paint_rev=2), then bump paint_dirty_rev -> 3,
    //    and call checked entrypoint with inflated covered_paint_rev=3: credential cap MUST preserve dirty!
    var surf_a2 = host.prepare_software_surface();
    if !surf_a2.credential.valid || surf_a2.credential.covered_paint_rev != 2u64 { return 16; }
    surf_a2.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(70u8, 100u8, 130u8)));
    host.driver.mark_paint_dirty();
    if host.driver.paint_dirty_rev != 3u64 { return 17; }
    let inflated_l = host.driver.layout_dirty_rev;
    let inflated_p = host.driver.paint_dirty_rev;
    let pkt_a2 = host.present_software_checked(
        surf_a2^,
        zui_abi.RectI.zero(),
        host.driver.env.rev,
        surf_a2.credential.output_seq,
        inflated_l,
        inflated_p
    ) match {
        Option.Some(p) => p,
        Option.None() => { return 18; }
    };
    if pkt_a2.candidate.covered_paint_rev != 2u64 { return 19; }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 20; }

    // 6. Prepare fresh credentialed frame B covering paint_dirty_rev == 3 -> submit -> all clean!
    var surf_b = host.prepare_software_surface();
    if !surf_b.credential.valid || surf_b.credential.covered_paint_rev != 3u64 { return 21; }
    surf_b.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(90u8, 160u8, 220u8)));
    let pkt_b = host.present_software(surf_b^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 22; }
    };
    if pkt_b.candidate.covered_paint_rev != 3u64 { return 23; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake {
        return 24;
    }
    return 0;
}

pub fn test_r8_linux_host_font_adapter_loads_real_freetype_harfbuzz_cjk() -> i32 {
    let specs = zlinux.discover_linux_system_fonts();
    if specs.len() < 2 { return 1; }

    var fonts = zlinux.create_linux_font_registry();
    if !fonts.has_freetype() { return 2; }
    if !fonts.has_harfbuzz() { return 3; }
    if fonts.face_count() < 2 { return 4; }

    let provider = zui_text.UnicodeProvider.builtin();
    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    style.line_height = 24.0;
    style.wrap = zui_abi.TextWrap.NoWrap;

    let sample = "搜索事件 42";
    let lay = zui_text.layout_paragraph(sample, 1u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.missing_glyph_count != 0 { return 5; }
    if lay.glyphs.len() != 7 { return 6; }
    if lay.metrics.width <= 40.0 { return 7; }

    // Verify every non-space glyph shapes to a real FreeType glyph_id and rasterizes non-empty pixels.
    var i: i64 = 0;
    while i < lay.glyphs.len() {
        let g = lay.glyphs.as_slice()[i];
        if g.codepoint != 0x0020u32 {
            if g.glyph_id == 0u32 || g.advance <= 0.0 { return 8; }
            let mask = fonts.rasterize_glyph(g.font, g.glyph_id, g.codepoint, 16.0);
            if mask.width <= 0 || mask.height <= 0 { return 9; }
            var nz: i64 = 0;
            var p: i64 = 0;
            while p < mask.pixels.len() {
                if mask.pixels.as_slice()[p] > 0u8 { nz += 1; }
                p += 1;
            }
            if nz < 10 { return 10; }
        }
        i += 1;
    }
    return 0;
}

pub fn test_r8_wayland_live_client_symbols_and_absent_display_guard() -> i32 {
    // 1. All 7 live Wayland client C ABI symbols must resolve in `libwayland-client.so.0`.
    let sym_probe = zlinux.WaylandLiveClient.probe_symbols();
    if !sym_probe.lib_loaded { return 1; }
    if !sym_probe.has_connect
        || !sym_probe.has_get_fd
        || !sym_probe.has_dispatch_pending
        || !sym_probe.has_flush
        || !sym_probe.has_roundtrip
        || !sym_probe.has_disconnect
        || !sym_probe.has_proxy_marshal_flags
        || !sym_probe.all_present()
    {
        return 2;
    }

    // 2. Non-existent Wayland socket MUST return Option.None() cleanly (never fake success).
    zlinux.WaylandLiveClient.connect("zui-nonexistent-wayland-display-999999") match {
        Option.None() => {}
        Option.Some(_) => { return 3; }
    };

    // 3. Default connect honors WAYLAND_DISPLAY truthfully (None when absent, live fd/flush/roundtrip when present).
    let rt_probe = zlinux.probe_linux_runtime();
    zlinux.WaylandLiveClient.connect_default() match {
        Option.None() => {
            if rt_probe.wayland_connected { return 4; }
        }
        Option.Some(client_val) => {
            var client = client_val;
            if !rt_probe.wayland_display_env_set { return 5; }
            if !client.is_connected() || !client.has_proxy_marshal_flags() { return 6; }
            if client.fd() < 0 { return 7; }
            if client.flush() < 0 || client.dispatch_pending() < 0 || client.roundtrip() < 0 {
                return 8;
            }
            client.disconnect();
            if client.is_connected() || client.fd() != -1 { return 9; }
        }
    };
    return 0;
}

pub fn test_r9_linux_prepare_reserves_monotonic_seq_and_rejects_pixel_credential_mismatch() -> i32 {
    let probe = zlinux.probe_linux_runtime();

    // =========================================================================
    // Counterexample 1: Stale red pixels A (seq 11) MUST NEVER confirm blue
    // candidate B (seq 12) at either package_software_surface OR commit_packaged_surface!
    // =========================================================================
    var host1 = zlinux.WaylandHost.new_desktop_wayland(1u64, 100.0, 60.0, 1.5, probe);
    if host1.driver.env.rev != 1u64 || host1.driver.paint_dirty_rev != 1u64 { return 1; }

    var red_a = host1.prepare_software_surface_with_seq(11u64);
    if !red_a.credential.valid || red_a.credential.output_seq != 11u64 { return 2; }
    if host1.shm.next_frame_seq != 12u64 { return 3; }
    red_a.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(220u8, 30u8, 30u8)));

    let (pkg_a_out, pkg_a_opt) = host1.package_prepared_surface(red_a^, zui_abi.RectI.zero());
    if !pkg_a_out.is_accepted() { return 4; }
    let pkt_a = pkg_a_opt match {
        Option.Some(p) => p,
        Option.None() => { return 5; }
    };
    if pkt_a.frame_seq != 11u64 || pkt_a.candidate.output_seq != 11u64 { return 6; }

    // New paint mutation arrives -> paint_dirty_rev == 2 -> prepare real blue frame B (seq 12).
    host1.driver.mark_paint_dirty();
    if host1.driver.paint_dirty_rev != 2u64 { return 7; }
    var blue_b = host1.prepare_software_surface_with_seq(12u64);
    if !blue_b.credential.valid || blue_b.credential.output_seq != 12u64 { return 8; }
    if blue_b.credential.covered_paint_rev != 2u64 { return 9; }
    blue_b.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(30u8, 90u8, 230u8)));
    let cand_b = zui_host.PresentCandidate.from_credential(blue_b.credential);

    // 1a. Pairing stale red_a pixels with blue cand_b at package_software_surface MUST be rejected
    //     BEFORE touching any slot, presented_frames, or HostDriver dirty/wake flags!
    let (bad_pkg_out, bad_pkg_opt) = host1.shm.package_software_surface(
        host1.driver^,
        red_a^,
        zui_abi.RectI.zero(),
        cand_b
    );
    if !bad_pkg_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 10; }
    bad_pkg_opt match {
        Option.None() => {}
        Option.Some(_) => { return 11; }
    };
    if host1.shm.active_slot != 0 || host1.shm.presented_frames != 0 { return 12; }
    if !host1.driver.dirty_paint || !host1.driver.pending_wake { return 13; }

    // 1b. Pairing stale pkt_a (red, seq 11) with cand_b (blue, seq 12) at commit_packaged_surface
    //     MUST be rejected with ZERO slot flip, ZERO presented_frames bump, ZERO last_presented_output_seq
    //     advance, and MUST preserve dirty_paint && pending_wake!
    let prev_rejected = host1.shm.rejected_stale_presents;
    let prev_late = host1.driver.late_present_receipts;
    let (bad_commit_out, bad_commit_opt) = host1.shm.commit_packaged_surface(
        host1.driver~,
        cand_b,
        pkt_a,
        zui_host.PresentOutcome.Accepted
    );
    if !bad_commit_out.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 14; }
    bad_commit_opt match {
        Option.None() => {}
        Option.Some(_) => { return 15; }
    };
    if host1.shm.active_slot != 0 || host1.shm.presented_frames != 0 { return 16; }
    if host1.driver.last_presented_output_seq != 0u64 { return 17; }
    if !host1.driver.dirty_paint || !host1.driver.pending_wake { return 18; }
    if host1.shm.rejected_stale_presents != prev_rejected + 1u64 { return 19; }
    if host1.driver.late_present_receipts != prev_late + 1u64 { return 20; }

    // 1c. Submitting real blue_b (seq 12) NOW SUCCEEDS and clears dirty_layout, dirty_paint, pending_wake!
    let (pkg_b_out, pkg_b_opt) = host1.package_prepared_surface(blue_b^, zui_abi.RectI.zero());
    if !pkg_b_out.is_accepted() { return 21; }
    let pkt_b = pkg_b_opt match {
        Option.Some(p) => p,
        Option.None() => { return 22; }
    };
    let (commit_b_out, commit_b_opt) = host1.commit_packaged_frame(pkt_b, zui_host.PresentOutcome.Accepted);
    if !commit_b_out.is_accepted() { return 23; }
    let committed_b = commit_b_opt match {
        Option.Some(p) => p,
        Option.None() => { return 24; }
    };
    if committed_b.frame_seq != 12u64 || committed_b.checksum_u64 != blue_b.checksum_u64() { return 25; }
    if host1.shm.active_slot != 1 || host1.shm.presented_frames != 1 { return 26; }
    if host1.driver.last_presented_output_seq != 12u64 { return 27; }
    if host1.driver.dirty_layout || host1.driver.dirty_paint || host1.driver.pending_wake { return 28; }

    // =========================================================================
    // Counterexample 2: Overlapping unprepared/uncommitted frames MUST reserve
    // distinct monotonic output_seq (1, 2); A -> B both commit cleanly;
    // fresh C(3) -> dirty -> D(4) submitted out of order D -> C commits ONLY D!
    // =========================================================================
    let probe2 = zlinux.probe_linux_runtime();
    var host2 = zlinux.WaylandHost.new_desktop_wayland(2u64, 120.0, 80.0, 1.0, probe2);
    var surf_a = host2.prepare_software_surface();
    host2.driver.mark_paint_dirty();
    var surf_b = host2.prepare_software_surface();

    if surf_a.credential.output_seq != 1u64 || surf_b.credential.output_seq != 2u64 { return 29; }
    if host2.shm.next_frame_seq != 3u64 { return 30; }
    surf_a.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 80u8, 120u8)));
    surf_b.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(60u8, 140u8, 200u8)));

    // Commit A (seq 1) then B (seq 2): BOTH succeed; A leaves dirty_paint armed, B clears all dirty/wake!
    let res_a = host2.present_software(surf_a^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 31; }
    };
    if res_a.frame_seq != 1u64 || !host2.driver.dirty_paint || !host2.driver.pending_wake { return 32; }

    let res_b = host2.present_software(surf_b^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 33; }
    };
    if res_b.frame_seq != 2u64 || host2.driver.last_presented_output_seq != 2u64 { return 34; }
    if host2.driver.dirty_layout || host2.driver.dirty_paint || host2.driver.pending_wake { return 35; }
    if host2.shm.presented_frames != 2 { return 36; }

    // Prepare C (seq 3), mark paint dirty, prepare D (seq 4), then commit OUT OF ORDER: D then C!
    host2.driver.mark_paint_dirty();
    var surf_c = host2.prepare_software_surface();
    host2.driver.mark_paint_dirty();
    var surf_d = host2.prepare_software_surface();
    if surf_c.credential.output_seq != 3u64 || surf_d.credential.output_seq != 4u64 { return 37; }
    surf_c.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(180u8, 40u8, 40u8)));
    surf_d.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 180u8, 90u8)));

    let res_d = host2.present_software(surf_d^, zui_abi.RectI.zero()) match {
        Option.Some(p) => p,
        Option.None() => { return 38; }
    };
    if res_d.frame_seq != 4u64 || host2.driver.last_presented_output_seq != 4u64 { return 39; }
    if host2.driver.dirty_paint || host2.driver.pending_wake { return 40; }

    // Late C (seq 3 <= 4) MUST be rejected while D stays live and clean!
    host2.present_software(surf_c^, zui_abi.RectI.zero()) match {
        Option.None() => {}
        Option.Some(_) => { return 41; }
    };
    if host2.driver.last_presented_output_seq != 4u64 { return 42; }
    if host2.shm.presented_frames != 3 { return 43; }
    if host2.driver.dirty_paint || host2.driver.pending_wake { return 44; }
    return 0;
}

pub fn test_r9_wayland_live_window_absent_display_returns_none_cleanly() -> i32 {
    // 1. Explicit nonexistent Wayland display MUST return Option.None() cleanly.
    zlinux.WaylandLiveWindow.open_display(
        "zui-nonexistent-wayland-display-999999",
        "ZUI Absent Check",
        320,
        240
    ) match {
        Option.None() => {}
        Option.Some(_) => { return 1; }
    };

    // 2. Absolute nonexistent socket path MUST return Option.None() cleanly.
    zlinux.WaylandLiveWindow.open_display(
        "/tmp/zui-nonexistent-wayland-sock-999999",
        "ZUI Absent Abs Check",
        320,
        240
    ) match {
        Option.None() => {}
        Option.Some(_) => { return 2; }
    };

    // 3. When WAYLAND_DISPLAY is unset, WaylandLiveWindow.open MUST return Option.None() without guessing.
    let rt_probe = zlinux.probe_linux_runtime();
    if !rt_probe.wayland_display_env_set {
        zlinux.WaylandLiveWindow.open("ZUI Unset Env Check", 320, 240) match {
            Option.None() => {}
            Option.Some(_) => { return 3; }
        };
    }

    // 4. Verify evdev keycode -> keysym mapping for core navigation & text keys.
    if zlinux.wl_evdev_keycode_to_keysym(1u32, false) != 65307u64 { return 4; }  // Escape
    if zlinux.wl_evdev_keycode_to_keysym(14u32, false) != 65288u64 { return 5; } // Backspace
    if zlinux.wl_evdev_keycode_to_keysym(15u32, false) != 65289u64 { return 6; } // Tab
    if zlinux.wl_evdev_keycode_to_keysym(28u32, false) != 65293u64 { return 7; } // Enter
    if zlinux.wl_evdev_keycode_to_keysym(57u32, false) != 32u64 { return 8; }    // Space
    if zlinux.wl_evdev_keycode_to_keysym(103u32, false) != 65362u64 { return 9; } // Up
    if zlinux.wl_evdev_keycode_to_keysym(108u32, false) != 65364u64 { return 10; } // Down
    if zlinux.wl_evdev_keycode_to_keysym(105u32, false) != 65361u64 { return 11; } // Left
    if zlinux.wl_evdev_keycode_to_keysym(106u32, false) != 65363u64 { return 12; } // Right
    if zlinux.wl_evdev_keycode_to_keysym(30u32, false) != 97u64 { return 13; }    // 'a'
    if zlinux.wl_evdev_keycode_to_keysym(30u32, true) != 65u64 { return 14; }     // 'A'
    if zlinux.wl_evdev_keycode_to_keysym(2u32, false) != 49u64 { return 15; }     // '1'
    return 0;
}

pub fn test_r9_wayland_live_window_weston_shm_configure_and_buffer_release() -> i32 {
    let rt_probe = zlinux.probe_linux_runtime();
    if !rt_probe.wayland_display_env_set {
        // No live Wayland compositor configured in environment -> verified by absent-display test above.
        return 0;
    }

    var win = zlinux.WaylandLiveWindow.open("ZUI Wayland Live", 960, 540) match {
        Option.Some(w) => w,
        Option.None() => { return 1; }
    };
    if !win.is_open || win.connection_fd() < 0 { return 2; }
    if win.configure_acks_count < 1u64 { return 3; }
    if win.protocol_errors_count != 0u64 { return 4; }

    let sid = zui_abi.SurfaceId.new(1u64, 1u64);
    var frame1 = zui_2d.SoftwareSurface.new(960, 540, 1.0, sid);
    frame1.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(32u8, 64u8, 128u8)));
    let out1 = win.present_surface_checked(frame1^);
    if !out1.is_accepted() || win.frames_committed_count != 1u64 { return 5; }

    var frame2 = zui_2d.SoftwareSurface.new(960, 540, 1.0, sid);
    frame2.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 150u8, 95u8)));
    let out2 = win.present_surface_checked(frame2^);
    if !out2.is_accepted() || win.frames_committed_count != 2u64 { return 6; }

    if !win.roundtrip() { return 7; }
    if win.protocol_errors_count != 0u64 { return 8; }

    // Commit Frame 3: MUST wait for/observe real Weston wl_buffer.release before reusing a slot!
    var frame3 = zui_2d.SoftwareSurface.new(960, 540, 1.0, sid);
    frame3.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(210u8, 130u8, 45u8)));
    let out3 = win.present_surface_checked(frame3^);
    if !out3.is_accepted() || win.frames_committed_count != 3u64 { return 9; }

    if !win.roundtrip() { return 10; }
    if win.buffers_released_count < 1u64 { return 11; }
    if win.protocol_errors_count != 0u64 { return 12; }

    // Resize surface to 640x360 -> cleanly recreates double-buffered wl_shm pool and commits Frames 4 & 5!
    let prev_releases = win.buffers_released_count;
    var frame4 = zui_2d.SoftwareSurface.new(640, 360, 1.0, sid);
    frame4.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(120u8, 60u8, 190u8)));
    let out4 = win.present_surface_checked(frame4^);
    if !out4.is_accepted() || win.frames_committed_count != 4u64 { return 13; }

    var frame5 = zui_2d.SoftwareSurface.new(640, 360, 1.0, sid);
    frame5.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(45u8, 180u8, 210u8)));
    let out5 = win.present_surface_checked(frame5^);
    if !out5.is_accepted() || win.frames_committed_count != 5u64 { return 14; }

    if !win.roundtrip() { return 15; }
    if win.buffers_released_count <= prev_releases { return 16; }
    if win.protocol_errors_count != 0u64 { return 17; }

    // Verify deadline-aware poll(2) idle wait & clean programmatic close event delivery.
    let now_ns = zlinux.monotonic_now_ns();
    let _ = win.wait_for_event_deadline(now_ns, now_ns +% 5000000u64, 10);
    win.request_close();
    var saw_close = false;
    var guard: i32 = 0;
    while guard < 16 && !saw_close {
        win.poll_next_event(1u64) match {
            zlinux.WaylandOsEvent.CloseRequested => { saw_close = true; }
            zlinux.WaylandOsEvent.None => { guard = 16; }
            _ => {}
        };
        guard += 1;
    }
    if !saw_close { return 18; }

    win.close();
    if win.is_open || win.connection_fd() != -1 { return 19; }
    if win.protocol_errors_count != 0u64 { return 20; }
    return 0;
}

pub fn test_r10_wayland_xdg_toplevel_close_over_socketpair() -> i32 {
    // 1. Create a real Linux kernel AF_UNIX SOCK_STREAM socketpair to simulate compositor -> client wire I/O.
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }

    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        client_fd,
        4u32,
        5u32,
        6u32,
        7u32,
        640,
        480,
    );
    if !win.is_open || win.connection_fd() != client_fd {
        zlinux.wl_close_fd(server_fd);
        return 2;
    }
    if win.xdg_toplevel_object_id() != 7u32 {
        zlinux.wl_close_fd(server_fd);
        return 3;
    }
    if win.compositor_close_events_count != 0u64 || win.close_requested {
        zlinux.wl_close_fd(server_fd);
        return 4;
    }

    // 2. Encode & send a real 8-byte Wayland wire packet for xdg_toplevel.close:
    //    sender = xdg_toplevel_id (7), size = 8, opcode = 1.
    var close_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_wire_header(close_pkt~, win.xdg_toplevel_object_id(), 8u32, 1u32);
    if close_pkt.len() != 8 {
        zlinux.wl_close_fd(server_fd);
        return 5;
    }
    if !zlinux.wl_send_wire_packet(server_fd, close_pkt.as_slice()) {
        zlinux.wl_close_fd(server_fd);
        return 6;
    }

    // 3. Kernel poll(2) wakes up and poll_next_event() reads, parses, counts, and emits CloseRequested!
    if !win.wait_for_event(50) {
        zlinux.wl_close_fd(server_fd);
        return 7;
    }
    let ev1 = win.poll_next_event(1u64);
    let got_close = ev1 match {
        zlinux.WaylandOsEvent.CloseRequested => true,
        _ => false,
    };
    if !got_close {
        zlinux.wl_close_fd(server_fd);
        return 8;
    }
    if !win.close_requested || win.compositor_close_events_count != 1u64 {
        zlinux.wl_close_fd(server_fd);
        return 9;
    }
    if win.protocol_errors_count != 0u64 {
        zlinux.wl_close_fd(server_fd);
        return 10;
    }

    // 4. Subsequent poll yields None cleanly; close() tears down with 0 protocol errors.
    let ev2 = win.poll_next_event(1u64);
    let got_none = ev2 match {
        zlinux.WaylandOsEvent.None => true,
        _ => false,
    };
    if !got_none {
        zlinux.wl_close_fd(server_fd);
        return 11;
    }

    win.close();
    zlinux.wl_close_fd(server_fd);
    if win.is_open || win.connection_fd() != -1 { return 12; }
    if win.protocol_errors_count != 0u64 { return 13; }
    return 0;
}

pub fn test_r10_wayland_present_failure_does_not_increment_frames() -> i32 {
    let sid = zui_abi.SurfaceId.new(1u64, 1u64);
    var surf_ok = zui_2d.SoftwareSurface.new(64, 64, 1.0, sid);
    surf_ok.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(20u8, 40u8, 80u8)));

    // 1. Compositor socket closed (peer EOF) -> present_surface_checked MUST reject without incrementing frames_committed_count!
    let (c_fd1, s_fd1) = zlinux.wl_create_unix_socketpair();
    if c_fd1 < 0 || s_fd1 < 0 { return 1; }
    var win1 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd1, 4u32, 5u32, 6u32, 7u32, 64, 64);
    zlinux.wl_close_fd(s_fd1);

    let po_eof = win1.present_surface_checked(surf_ok^);
    if po_eof.is_accepted() || !po_eof.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 2; }
    if win1.frames_committed_count != 0u64 { return 3; }
    if win1.roundtrip() { return 4; }
    win1.close();

    // 2. Invalid surface dimensions / truncated pixel buffer on open socket -> rejected, frames_committed_count stays 0!
    let (c_fd2, s_fd2) = zlinux.wl_create_unix_socketpair();
    if c_fd2 < 0 || s_fd2 < 0 { return 5; }
    var win2 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd2, 4u32, 5u32, 6u32, 7u32, 64, 64);

    var surf_bad = zui_2d.SoftwareSurface.new(64, 64, 1.0, sid);
    surf_bad.linear_pixels.clear();
    let po_bad = win2.present_surface_checked(surf_bad^);
    if po_bad.is_accepted() || !po_bad.eq(zui_host.PresentOutcome.RejectedStaleSurface) {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 6;
    }
    if win2.frames_committed_count != 0u64 {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 7;
    }

    // 3. Compositor sends wl_display(1).error(object_id=5, code=1, message="") -> present_surface_checked MUST reject!
    var err_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_wire_header(err_pkt~, 1u32, 20u32, 0u32);
    zlinux.wl_encode_u32_le(err_pkt~, 5u32);
    zlinux.wl_encode_u32_le(err_pkt~, 1u32);
    zlinux.wl_encode_u32_le(err_pkt~, 1u32);
    zlinux.wl_encode_u32_le(err_pkt~, 0u32);
    if !zlinux.wl_send_wire_packet(s_fd2, err_pkt.as_slice()) {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 8;
    }
    let po_err = win2.present_surface_checked(surf_ok^);
    if po_err.is_accepted() {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 9;
    }
    if win2.protocol_errors_count != 1u64 || win2.last_error_object_id != 5u32 || win2.last_error_code != 1u32 {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 10;
    }
    if win2.frames_committed_count != 0u64 {
        win2.close();
        zlinux.wl_close_fd(s_fd2);
        return 11;
    }

    win2.close();
    zlinux.wl_close_fd(s_fd2);
    return 0;
}

pub fn test_r11_wayland_bounded_release_wait_delayed_eof_and_error() -> i32 {
    // 1. Delayed async wl_buffer.release (~15ms from forked peer over real AF_UNIX socketpair):
    //    MUST wake immediately upon release (< 250ms, never waiting out 500ms!) and clear slot_busy[0].
    let (c_fd1, s_fd1) = zlinux.wl_create_unix_socketpair();
    if c_fd1 < 0 || s_fd1 < 0 { return 1; }
    var pid1: i32 = -1;
    trust { pid1 = fork(); }
    if pid1 < 0 {
        zlinux.wl_close_fd(c_fd1);
        zlinux.wl_close_fd(s_fd1);
        return 2;
    }
    if pid1 == 0 {
        zlinux.wl_close_fd(c_fd1);
        trust { let _ = usleep(15000u32); }
        var rel_pkt: Vec<u8> = Vec.new();
        zlinux.wl_encode_wire_header(rel_pkt~, 8u32, 8u32, 0u32);
        let sent = zlinux.wl_send_wire_packet(s_fd1, rel_pkt.as_slice());
        zlinux.wl_close_fd(s_fd1);
        trust { _exit(if sent { 0 } else { 1 }); }
    }
    zlinux.wl_close_fd(s_fd1);
    var win1 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd1, 4u32, 5u32, 6u32, 7u32, 320, 240);
    win1.set_test_buffer_ids(8u32, 9u32);
    win1.slot_busy[0] = true;
    let t1_start = zlinux.monotonic_now_ns();
    let ok1 = win1.wait_for_buffer_release_bounded(1u64, 500000000u64, 1u64);
    let t1_elapsed = zlinux.monotonic_now_ns() - t1_start;
    var st1: i32 = 0;
    trust { let _ = waitpid(pid1, st1.~&, 0); }
    if !ok1 || win1.buffers_released_count != 1u64 || win1.slot_busy[0] || win1.protocol_errors_count != 0u64 {
        win1.close();
        return 3;
    }
    if t1_elapsed < 5000000u64 || t1_elapsed >= 250000000u64 {
        win1.close();
        return 4;
    }
    win1.close();

    // 2. Delayed peer disconnect (EOF after ~10ms, no release):
    //    MUST detect recv==0 -> disconnected and stop immediately (< 250ms, never hanging for 500ms!).
    let (c_fd2, s_fd2) = zlinux.wl_create_unix_socketpair();
    if c_fd2 < 0 || s_fd2 < 0 { return 5; }
    var pid2: i32 = -1;
    trust { pid2 = fork(); }
    if pid2 < 0 {
        zlinux.wl_close_fd(c_fd2);
        zlinux.wl_close_fd(s_fd2);
        return 6;
    }
    if pid2 == 0 {
        zlinux.wl_close_fd(c_fd2);
        trust { let _ = usleep(10000u32); }
        zlinux.wl_close_fd(s_fd2);
        trust { _exit(0); }
    }
    zlinux.wl_close_fd(s_fd2);
    var win2 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd2, 4u32, 5u32, 6u32, 7u32, 320, 240);
    let t2_start = zlinux.monotonic_now_ns();
    let ok2 = win2.wait_for_buffer_release_bounded(1u64, 500000000u64, 1u64);
    let t2_elapsed = zlinux.monotonic_now_ns() - t2_start;
    var st2: i32 = 0;
    trust { let _ = waitpid(pid2, st2.~&, 0); }
    if ok2 || win2.is_connected() || win2.buffers_released_count != 0u64 {
        win2.close();
        return 7;
    }
    if t2_elapsed >= 250000000u64 {
        win2.close();
        return 8;
    }
    win2.close();

    // 3. Delayed wl_display.error followed immediately by peer close (~10ms):
    //    MUST dispatch the protocol error even when EOF arrives together, and stop immediately!
    let (c_fd3, s_fd3) = zlinux.wl_create_unix_socketpair();
    if c_fd3 < 0 || s_fd3 < 0 { return 9; }
    var pid3: i32 = -1;
    trust { pid3 = fork(); }
    if pid3 < 0 {
        zlinux.wl_close_fd(c_fd3);
        zlinux.wl_close_fd(s_fd3);
        return 10;
    }
    if pid3 == 0 {
        zlinux.wl_close_fd(c_fd3);
        trust { let _ = usleep(10000u32); }
        var err_pkt: Vec<u8> = Vec.new();
        zlinux.wl_encode_wire_header(err_pkt~, 1u32, 20u32, 0u32);
        zlinux.wl_encode_u32_le(err_pkt~, 8u32);
        zlinux.wl_encode_u32_le(err_pkt~, 2u32);
        zlinux.wl_encode_u32_le(err_pkt~, 1u32);
        zlinux.wl_encode_u32_le(err_pkt~, 0u32);
        let sent = zlinux.wl_send_wire_packet(s_fd3, err_pkt.as_slice());
        zlinux.wl_close_fd(s_fd3);
        trust { _exit(if sent { 0 } else { 1 }); }
    }
    zlinux.wl_close_fd(s_fd3);
    var win3 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd3, 4u32, 5u32, 6u32, 7u32, 320, 240);
    let t3_start = zlinux.monotonic_now_ns();
    let ok3 = win3.wait_for_buffer_release_bounded(1u64, 500000000u64, 1u64);
    let t3_elapsed = zlinux.monotonic_now_ns() - t3_start;
    var st3: i32 = 0;
    trust { let _ = waitpid(pid3, st3.~&, 0); }
    if ok3 || win3.protocol_errors_count != 1u64 || win3.last_error_object_id != 8u32 || win3.last_error_code != 2u32 {
        win3.close();
        return 11;
    }
    if t3_elapsed >= 250000000u64 {
        win3.close();
        return 12;
    }
    win3.close();

    // 4. Compositor sends xdg_toplevel.close without release -> stops immediately!
    let (c_fd4, s_fd4) = zlinux.wl_create_unix_socketpair();
    if c_fd4 < 0 || s_fd4 < 0 { return 13; }
    var close_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_wire_header(close_pkt~, 7u32, 8u32, 1u32);
    if !zlinux.wl_send_wire_packet(s_fd4, close_pkt.as_slice()) {
        zlinux.wl_close_fd(c_fd4);
        zlinux.wl_close_fd(s_fd4);
        return 14;
    }
    var win4 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd4, 4u32, 5u32, 6u32, 7u32, 320, 240);
    let t4_start = zlinux.monotonic_now_ns();
    let ok4 = win4.wait_for_buffer_release_bounded(1u64, 500000000u64, 1u64);
    let t4_elapsed = zlinux.monotonic_now_ns() - t4_start;
    if ok4 || !win4.close_requested || win4.compositor_close_events_count != 1u64 || t4_elapsed >= 100000000u64 {
        win4.close();
        zlinux.wl_close_fd(s_fd4);
        return 15;
    }
    win4.close();
    zlinux.wl_close_fd(s_fd4);

    // 5. Silent peer hits bounded monotonic deadline cleanly (~25ms) while staying connected.
    let (c_fd5, s_fd5) = zlinux.wl_create_unix_socketpair();
    if c_fd5 < 0 || s_fd5 < 0 { return 16; }
    var win5 = zlinux.WaylandLiveWindow.attach_connected_socket_for_wire_test(c_fd5, 4u32, 5u32, 6u32, 7u32, 320, 240);
    let t5_start = zlinux.monotonic_now_ns();
    let ok5 = win5.wait_for_buffer_release_bounded(1u64, 25000000u64, 1u64);
    let t5_elapsed = zlinux.monotonic_now_ns() - t5_start;
    if ok5 || !win5.is_connected() || win5.buffers_released_count != 0u64 {
        win5.close();
        zlinux.wl_close_fd(s_fd5);
        return 17;
    }
    if t5_elapsed < 18000000u64 || t5_elapsed >= 200000000u64 {
        win5.close();
        zlinux.wl_close_fd(s_fd5);
        return 18;
    }
    win5.close();
    zlinux.wl_close_fd(s_fd5);
    return 0;
}

pub fn test_w3_wayland_zwp_text_input_v3_unix_socketpair_roundtrip() -> i32 {
    // Real AF_UNIX SOCK_STREAM socketpair: client runs full Wayland registry bind +
    // zwp_text_input_manager_v3.get_text_input + enable/surrounding/content_type/cursor_rect/commit
    // and receives real binary Wayland wire events (enter -> preedit -> done -> stale done reject ->
    // delete+commit+clear preedit -> done -> preedit -> leave) applied to zui_host.TextSession!
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }

    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !win.send_get_registry() {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 2;
    }

    // 1. Server verifies real wl_display(1).get_registry(2) request bytes from AF_UNIX socket!
    var srv_rx: Vec<u8> = Vec.new();
    let n0 = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    if n0 != 12 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 3;
    }
    let rx0 = srv_rx.as_slice();
    let req_obj0 = zlinux.wl_read_wire_u32_le(rx0, 0);
    let req_w1_0 = zlinux.wl_read_wire_u32_le(rx0, 4);
    let req_new_reg = zlinux.wl_read_wire_u32_le(rx0, 8);
    if req_obj0 != 1u32 || (req_w1_0 >> 16u32) != 12u32 || (req_w1_0 & 65535u32) != 1u32 || req_new_reg != 2u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 4;
    }

    // 2. Server advertises wl_compositor, zwp_text_input_manager_v3 (BEFORE wl_seat!), and wl_seat.
    var globals_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_event_registry_global(globals_pkt~, 1u32, "wl_compositor", 4u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 17u32, "zwp_text_input_manager_v3", 1u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 5u32, "wl_seat", 5u32);
    if !zlinux.wl_send_wire_packet(server_fd, globals_pkt.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 5;
    }

    // Client drains globals -> automatically binds all 3 and emits get_text_input(ti_id, seat_id)!
    let _ = win.wait_for_event(50);
    if !win.text_input_v3_advertised() || !win.has_text_input_v3() {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 6;
    }
    if win.text_input_manager_v3_global_name != 17u32 || win.text_input_manager_v3_global_version != 1u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 7;
    }
    let mgr_id = win.text_input_manager_v3_id;
    let ti_id = win.text_input_v3_id;
    if mgr_id == 0u32 || ti_id == 0u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 8;
    }

    // Server reads client's bind + get_text_input wire messages and verifies exact opcodes & IDs!
    srv_rx.clear();
    let n1 = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    if n1 <= 0 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 9;
    }
    var saw_bind_ti_mgr = false;
    var saw_get_text_input = false;
    {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if sz < 8 || off + sz > buf.len() {
                win.close();
                zlinux.wl_close_fd(server_fd);
                return 10;
            }
            if oid == 2u32 && op == 0u32 {
                // wl_registry.bind(name, interface, version, new_id)
                let bname = zlinux.wl_read_wire_u32_le(buf, off + 8);
                var is_null = false;
                var iface_s = string.empty();
                let after_s = zlinux.wl_decode_wire_str(buf, off + 12, off + sz, is_null~, iface_s~);
                if after_s >= 0 && after_s + 8 <= off + sz && !is_null {
                    if bytes_eq(string.as_bytes(iface_s^), "zwp_text_input_manager_v3") {
                        let bver = zlinux.wl_read_wire_u32_le(buf, after_s);
                        let bnid = zlinux.wl_read_wire_u32_le(buf, after_s + 4);
                        if bname == 17u32 && bver == 1u32 && bnid == mgr_id {
                            saw_bind_ti_mgr = true;
                        }
                    }
                }
            } else if oid == mgr_id && op == 1u32 && sz == 16 {
                // zwp_text_input_manager_v3.get_text_input(new_id, seat)
                let new_ti = zlinux.wl_read_wire_u32_le(buf, off + 8);
                let seat_arg = zlinux.wl_read_wire_u32_le(buf, off + 12);
                if new_ti == ti_id && seat_arg != 0u32 {
                    saw_get_text_input = true;
                }
            }
            off += sz;
        }
    }
    if !saw_bind_ti_mgr || !saw_get_text_input {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 11;
    }

    // 3. Client opens real zui_host.TextSession and sends enable + set_surrounding_text +
    //    set_content_type + set_cursor_rectangle + commit over AF_UNIX!
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);
    let sid = zui_abi.SessionId.new(root, hview, 1u32, 1u64);
    let binding = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, binding, "你好!", 1u64, false);
    session.update_caret_geometry(zui_abi.RectF.new(120.0, 48.0, 2.0, 18.0), 1u64);

    if !win.text_input_enable() { win.close(); zlinux.wl_close_fd(server_fd); return 12; }
    if !win.text_input_sync_from_session(
        session^,
        1u64,
        zlinux.wl_ti_hint_completion() | zlinux.wl_ti_hint_spellcheck(),
        zlinux.wl_ti_purpose_normal()
    ) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 13;
    }
    if win.text_input_commit_serial != 1u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 14;
    }

    // Server reads and validates EVERY single zwp_text_input_v3 request byte-for-byte!
    srv_rx.clear();
    let n2 = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    if n2 <= 0 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 15;
    }
    var saw_enable = false;
    var saw_surrounding = false;
    var saw_content_type = false;
    var saw_cursor_rect = false;
    var saw_commit = false;
    {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if oid != ti_id || sz < 8 || off + sz > buf.len() {
                win.close();
                zlinux.wl_close_fd(server_fd);
                return 16;
            }
            if op == 1u32 && sz == 8 {
                saw_enable = true;
            } else if op == 3u32 {
                // set_surrounding_text("你好!", cursor=7, anchor=7)
                var is_null = false;
                var txt = string.empty();
                let after_s = zlinux.wl_decode_wire_str(buf, off + 8, off + sz, is_null~, txt~);
                if after_s >= 0 && after_s + 8 == off + sz && !is_null {
                    let cur = zlinux.wl_read_wire_i32_le(buf, after_s);
                    let anc = zlinux.wl_read_wire_i32_le(buf, after_s + 4);
                    if bytes_eq(string.as_bytes(txt^), "你好!") && cur == 7 && anc == 7 {
                        saw_surrounding = true;
                    }
                }
            } else if op == 5u32 && sz == 16 {
                let hint = zlinux.wl_read_wire_u32_le(buf, off + 8);
                let purp = zlinux.wl_read_wire_u32_le(buf, off + 12);
                if hint == (zlinux.wl_ti_hint_completion() | zlinux.wl_ti_hint_spellcheck())
                    && purp == zlinux.wl_ti_purpose_normal()
                {
                    saw_content_type = true;
                }
            } else if op == 6u32 && sz == 24 {
                let rx = zlinux.wl_read_wire_i32_le(buf, off + 8);
                let ry = zlinux.wl_read_wire_i32_le(buf, off + 12);
                let rw = zlinux.wl_read_wire_i32_le(buf, off + 16);
                let rh = zlinux.wl_read_wire_i32_le(buf, off + 20);
                if rx == 120 && ry == 48 && rw == 2 && rh == 18 {
                    saw_cursor_rect = true;
                }
            } else if op == 7u32 && sz == 8 {
                saw_commit = true;
            }
            off += sz;
        }
    }
    if !saw_enable || !saw_surrounding || !saw_content_type || !saw_cursor_rect || !saw_commit {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 17;
    }

    // 4. Server sends enter(surface=5) -> preedit_string("拼音", 0, 6) -> done(1)!
    var ev1: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev1~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_preedit_string(ev1~, ti_id, false, "拼音", 0, 6);
    zlinux.wl_ti_encode_event_done(ev1~, ti_id, 1u32);
    if !zlinux.wl_send_wire_packet(server_fd, ev1.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 18;
    }

    let _ = win.wait_for_event(50);
    let applied1 = win.pump_text_input_session(session~);
    if applied1 != 1 || !win.text_input_focused || win.text_input_entered_surface_id != 5u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 19;
    }
    if !session.preedit_active || !bytes_eq(session.preedit_bytes(), "拼音") {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 20;
    }
    if session.preedit_cursor_byte != 0 || win.text_input_last_preedit_cursor_end != 6 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 21;
    }
    if session.doc_rev != 1u64 || win.text_input_last_cursor_rect.x != 120 || win.text_input_last_cursor_rect.y != 48 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 22;
    }

    // 5. Client issues commit #2 (serial=2); server sends done(1) (serial != commit_serial) on SAME active session.
    //    Per wayland-protocols 1.36 zwp_text_input_v3.done (L422-L433): MUST STILL apply user text input,
    //    increment text_input_serial_mismatch_count, set awaiting_serial_sync = true, and defer state sync
    //    until a subsequent done(serial == commit_serial) arrives!
    if !win.text_input_commit() || win.text_input_commit_serial != 2u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 23;
    }
    var mismatch_ev: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(mismatch_ev~, ti_id, false, "同步");
    zlinux.wl_ti_encode_event_done(mismatch_ev~, ti_id, 1u32);
    if !zlinux.wl_send_wire_packet(server_fd, mismatch_ev.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 24;
    }
    let _ = win.wait_for_event(50);
    let applied_mismatch = win.pump_text_input_session(session~);
    if applied_mismatch != 1
        || win.text_input_serial_mismatch_count != 1u64
        || !win.text_input_awaiting_serial_sync
    {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 25;
    }
    if !bytes_eq(session.committed_bytes(), "你好!同步") || session.preedit_active {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 26;
    }
    // Compositor-side state re-sync for the same session MUST be deferred while awaiting_serial_sync == true.
    if win.text_input_sync_from_session(
        session^,
        1u64,
        zlinux.wl_ti_hint_completion(),
        zlinux.wl_ti_purpose_normal()
    ) || win.text_input_commit_serial != 2u32 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 260;
    }

    // 6. Server sends delete_surrounding_text(7, 0) (deletes "!同步") + commit_string("中文输入")
    //    + preedit_string("", 0, 0) + done(2) (matching commit_serial=2) -> clears awaiting_serial_sync!
    var ev2: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev2~, ti_id, 7u32, 0u32);
    zlinux.wl_ti_encode_event_commit_string(ev2~, ti_id, false, "中文输入");
    zlinux.wl_ti_encode_event_preedit_string(ev2~, ti_id, false, "", 0, 0);
    zlinux.wl_ti_encode_event_done(ev2~, ti_id, 2u32);
    if !zlinux.wl_send_wire_packet(server_fd, ev2.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 27;
    }
    let _ = win.wait_for_event(50);
    let applied2 = win.pump_text_input_session(session~);
    if applied2 != 1 || session.preedit_active || win.text_input_awaiting_serial_sync {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 28;
    }
    if !bytes_eq(session.committed_bytes(), "你好中文输入") || session.sel_active_byte != 18 {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 29;
    }

    // 7. Active preedit followed by leave(5) -> MUST clear preedit WITHOUT auto-committing,
    //    and any post-leave done event MUST be strictly rejected!
    var ev3a: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_preedit_string(ev3a~, ti_id, false, "未提交", 0, 9);
    zlinux.wl_ti_encode_event_done(ev3a~, ti_id, 2u32);
    if !zlinux.wl_send_wire_packet(server_fd, ev3a.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 30;
    }
    let _ = win.wait_for_event(50);
    let applied3a = win.pump_text_input_session(session~);
    if applied3a != 1 || !session.preedit_active || !bytes_eq(session.preedit_bytes(), "未提交") {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 300;
    }
    var ev3b: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_leave(ev3b~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_commit_string(ev3b~, ti_id, false, "离开后脏数据");
    zlinux.wl_ti_encode_event_done(ev3b~, ti_id, 2u32);
    if !zlinux.wl_send_wire_packet(server_fd, ev3b.as_slice()) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 301;
    }
    let _ = win.wait_for_event(50);
    let applied3b = win.pump_text_input_session(session~);
    if applied3b != 0 || session.preedit_active || win.text_input_focused || win.text_input_enabled {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 31;
    }
    if !bytes_eq(session.committed_bytes(), "你好中文输入")
        || win.text_input_leave_count != 1u64
        || win.text_input_stale_done_rejected_count != 1u64
        || win.dropped_stale_session_events != 1u64
    {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 32;
    }

    // 8. Clean close emits destroy on zwp_text_input_v3 -> zwp_text_input_manager_v3 with 0 protocol errors!
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 10); // drain commit #2
    srv_rx.clear();
    win.close();
    let n_close = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    var saw_ti_destroy = false;
    var saw_mgr_destroy = false;
    if n_close > 0 {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if oid == ti_id && op == 0u32 && sz == 8 { saw_ti_destroy = true; }
            if oid == mgr_id && op == 0u32 && sz == 8 { saw_mgr_destroy = true; }
            off += sz;
        }
    }
    zlinux.wl_close_fd(server_fd);
    if !saw_ti_destroy || !saw_mgr_destroy || win.protocol_errors_count != 0u64 {
        return 33;
    }
    return 0;
}

fn setup_text_input_v3_socketpair_win(
    client_fd: i32,
    server_fd: i32,
    out_win: zlinux.WaylandLiveWindow~
) -> bool {
    let _ = client_fd;
    if !out_win.send_get_registry() { return false; }
    var rx: Vec<u8> = Vec.new();
    if zlinux.wl_recv_wire_bytes_poll(server_fd, rx~, 100) <= 0 { return false; }
    var globals_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_event_registry_global(globals_pkt~, 1u32, "wl_compositor", 4u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 17u32, "zwp_text_input_manager_v3", 1u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 5u32, "wl_seat", 5u32);
    if !zlinux.wl_send_wire_packet(server_fd, globals_pkt.as_slice()) { return false; }
    let _ = out_win.wait_for_event(50);
    rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, rx~, 50);
    return out_win.has_text_input_v3();
}

pub fn test_w3_wayland_text_input_v3_cross_field_isolation_and_serial_sync() -> i32 {
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close();
        zlinux.wl_close_fd(server_fd);
        return 2;
    }
    let ti_id = win.text_input_v3_id;
    var srv_rx: Vec<u8> = Vec.new();

    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);
    let sid_a = zui_abi.SessionId.new(root, hview, 1u32, 1u64);
    let bind_a = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var field_a = zui_host.TextSession.open(sid_a, bind_a, "", 1u64, false);

    let sid_b = zui_abi.SessionId.new(root, hview, 2u32, 2u64);
    let bind_b = zui_abi.BindingId.new(root, 2u32, 2u64, 2u64);
    var field_b = zui_host.TextSession.open(sid_b, bind_b, "乙", 1u64, false);

    // 1. Exact GPT-6 Round-15 P0 repro:
    //    Field A is enabled/synced and receives enter -> commit_string("甲") -> done(1) (decoded & queued).
    //    Client disables & commits A, then enables & syncs Field B ("乙", distinct SessionId & BindingId).
    //    pump_text_input_session(B) MUST return applied == 0, B MUST remain strictly "乙" (NEVER "乙甲"),
    //    and the stale queued event MUST be counted as rejected!
    if !win.text_input_enable() { win.close(); zlinux.wl_close_fd(server_fd); return 3; }
    if !win.text_input_sync_from_session(field_a^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    var ev_a: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev_a~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_commit_string(ev_a~, ti_id, false, "甲");
    zlinux.wl_ti_encode_event_done(ev_a~, ti_id, 1u32);
    if !zlinux.wl_send_wire_packet(server_fd, ev_a.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }
    // Decode and queue Field A's "甲" without pumping into Field A yet.
    let _ = win.wait_for_event(50);

    // Disable & commit Field A, then enable & sync Field B!
    if !win.text_input_disable() || !win.text_input_commit() {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    if !win.text_input_enable() || !win.text_input_sync_from_session(field_b^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 7;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    let applied_b = win.pump_text_input_session(field_b~);
    if applied_b != 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 8;
    }
    if !bytes_eq(field_b.committed_bytes(), "乙") || !bytes_eq(field_a.committed_bytes(), "") {
        win.close(); zlinux.wl_close_fd(server_fd); return 9;
    }
    if win.dropped_stale_session_events != 1u64 || win.text_input_stale_done_rejected_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 10;
    }

    // 2. Direct field switch via text_input_sync_from_session(C) without disable():
    //    Queued commit for Field B ("丙") MUST NOT leak into Field C ("丁")!
    let sid_c = zui_abi.SessionId.new(root, hview, 3u32, 3u64);
    let bind_c = zui_abi.BindingId.new(root, 3u32, 3u64, 3u64);
    var field_c = zui_host.TextSession.open(sid_c, bind_c, "丁", 1u64, false);

    var ev_b: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(ev_b~, ti_id, false, "丙");
    zlinux.wl_ti_encode_event_done(ev_b~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_b.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 11;
    }
    let _ = win.wait_for_event(50);

    if !win.text_input_sync_from_session(field_c^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 12;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    let applied_c = win.pump_text_input_session(field_c~);
    if applied_c != 0 || !bytes_eq(field_c.committed_bytes(), "丁") || win.dropped_stale_session_events != 2u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 13;
    }

    // 3. Mismatched target passed directly to pump_text_input_session (Field C active, caller passes B):
    //    MUST reject & drop, leaving B strictly "乙"!
    var ev_c_wrong_target: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(ev_c_wrong_target~, ti_id, false, "戊");
    zlinux.wl_ti_encode_event_done(ev_c_wrong_target~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_c_wrong_target.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 14;
    }
    let _ = win.wait_for_event(50);
    let applied_wrong = win.pump_text_input_session(field_b~);
    if applied_wrong != 0 || !bytes_eq(field_b.committed_bytes(), "乙") || win.dropped_stale_session_events != 3u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 15;
    }

    // 4. Same active session (Field C) with done(serial != commit_serial) -> MUST STILL APPLY edit,
    //    set awaiting_serial_sync = true, then subsequent done(commit_serial) clears awaiting_serial_sync = false!
    let prev_serial = win.text_input_commit_serial;
    if !win.text_input_commit() || win.text_input_commit_serial != (prev_serial +% 1u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 16;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    var ev_c_mismatch: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(ev_c_mismatch~, ti_id, false, "续");
    zlinux.wl_ti_encode_event_done(ev_c_mismatch~, ti_id, prev_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_c_mismatch.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 17;
    }
    let _ = win.wait_for_event(50);
    let applied_same_mismatch = win.pump_text_input_session(field_c~);
    if applied_same_mismatch != 1
        || !bytes_eq(field_c.committed_bytes(), "丁续")
        || !win.text_input_awaiting_serial_sync
        || win.text_input_serial_mismatch_count != 1u64
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 18;
    }
    // Re-sync for same session deferred while awaiting_serial_sync == true
    if win.text_input_sync_from_session(field_c^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 19;
    }
    // Subsequent done(commit_serial) clears awaiting_serial_sync and re-enables state sync!
    var ev_c_sync: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_done(ev_c_sync~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_c_sync.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 20;
    }
    let _ = win.wait_for_event(50);
    let applied_sync = win.pump_text_input_session(field_c~);
    if applied_sync != 1 || win.text_input_awaiting_serial_sync {
        win.close(); zlinux.wl_close_fd(server_fd); return 21;
    }
    if !win.text_input_sync_from_session(field_c^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 22;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    // 5. Revoked session MUST reject queued events even with matching enable_gen!
    var ev_c_revoked: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(ev_c_revoked~, ti_id, false, "已撤销");
    zlinux.wl_ti_encode_event_done(ev_c_revoked~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_c_revoked.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 23;
    }
    let _ = win.wait_for_event(50);
    field_c.revoke();
    let applied_rev = win.pump_text_input_session(field_c~);
    if applied_rev != 0 || !bytes_eq(field_c.committed_bytes(), "丁续") || win.dropped_stale_session_events != 4u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 24;
    }

    // 6. In-flight unread socket buffer race:
    //    Compositor sends commit_string("旧在途") + done(old_serial) BEFORE client switches to Field D ("新"),
    //    and client switches without reading socket first -> pump_text_input_session(D) MUST reject it!
    let old_serial = win.text_input_commit_serial;
    var ev_inflight: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_commit_string(ev_inflight~, ti_id, false, "旧在途");
    zlinux.wl_ti_encode_event_done(ev_inflight~, ti_id, old_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_inflight.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 25;
    }
    let sid_d = zui_abi.SessionId.new(root, hview, 4u32, 4u64);
    let bind_d = zui_abi.BindingId.new(root, 4u32, 4u64, 4u64);
    var field_d = zui_host.TextSession.open(sid_d, bind_d, "新", 1u64, false);
    if !win.text_input_disable() || !win.text_input_commit() {
        win.close(); zlinux.wl_close_fd(server_fd); return 26;
    }
    if !win.text_input_enable() || !win.text_input_sync_from_session(field_d^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 27;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    let applied_d = win.pump_text_input_session(field_d~);
    if applied_d != 0 || !bytes_eq(field_d.committed_bytes(), "新") || win.dropped_stale_session_events != 5u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 28;
    }

    win.close();
    zlinux.wl_close_fd(server_fd);
    return 0;
}

fn is_valid_utf8_bytes(bs: [u8]^) -> bool {
    var i: i64 = 0;
    let n = bs.len();
    while i < n {
        let b0 = bs[i];
        if (b0 & 128u8) == 0u8 {
            i += 1;
        } else if (b0 & 224u8) == 192u8 {
            if i + 1 >= n || (bs[i + 1] & 192u8) != 128u8 { return false; }
            i += 2;
        } else if (b0 & 240u8) == 224u8 {
            if i + 2 >= n || (bs[i + 1] & 192u8) != 128u8 || (bs[i + 2] & 192u8) != 128u8 { return false; }
            i += 3;
        } else if (b0 & 248u8) == 240u8 {
            if i + 3 >= n || (bs[i + 1] & 192u8) != 128u8 || (bs[i + 2] & 192u8) != 128u8 || (bs[i + 3] & 192u8) != 128u8 { return false; }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

fn slice_eq(buf: [u8]^, start: i64, end: i64, expected: [u8]^) -> bool {
    if start < 0 || end < start || end > buf.len() { return false; }
    if (end - start) != expected.len() { return false; }
    var i: i64 = 0;
    while i < expected.len() {
        if buf[start + i] != expected[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn test_w3_wayland_set_surrounding_text_4000_byte_utf8_boundary_and_password_redaction() -> i32 {
    // Construct >5000 bytes of multi-byte Chinese UTF-8 text:
    // 160 * "中文测试样例" (2880 bytes) + "【中段定位】" (18 bytes) + 150 * "汉字边界验证" (2700 bytes) + "【尾部定位】" (18 bytes)
    // Total = 5616 bytes (all 3-byte UTF-8 CJK codepoints!).
    var big = string.empty();
    var i: i64 = 0;
    while i < 160 {
        string.append(big~, "中文测试样例", 16384) match { .ok(_) => {} .err(_) => {} };
        i += 1;
    }
    let mid_start = string.byte_len(big^);
    string.append(big~, "【中段定位】", 16384) match { .ok(_) => {} .err(_) => {} };
    let mid_end = string.byte_len(big^);

    i = 0;
    while i < 150 {
        string.append(big~, "汉字边界验证", 16384) match { .ok(_) => {} .err(_) => {} };
        i += 1;
    }
    let tail_start = string.byte_len(big^);
    string.append(big~, "【尾部定位】", 16384) match { .ok(_) => {} .err(_) => {} };
    let tail_end = string.byte_len(big^);

    let full = string.as_bytes(big^);
    if full.len() != 5616 || !is_valid_utf8_bytes(full) {
        return 1;
    }

    // 1. Middle cursor & anchor around "【中段定位】" (2880..2898)
    let sw_mid = zlinux.slice_surrounding_text_4000(full, mid_end, mid_start);
    let mid_out = string.as_bytes(sw_mid.text^);
    if !sw_mid.truncated || mid_out.len() > 4000 || mid_out.len() < 3990 {
        return 2;
    }
    if (mid_out[0] & 192u8) == 128u8 || !is_valid_utf8_bytes(mid_out) {
        return 3;
    }
    if sw_mid.anchor < 0 || sw_mid.cursor < 0 || i64(sw_mid.cursor) > mid_out.len() || i64(sw_mid.anchor) > mid_out.len() {
        return 4;
    }
    if !slice_eq(mid_out, i64(sw_mid.anchor), i64(sw_mid.cursor), "【中段定位】") {
        return 5;
    }

    // 2. End cursor & anchor around "【尾部定位】" (5598..5616)
    let sw_tail = zlinux.slice_surrounding_text_4000(full, tail_end, tail_start);
    let tail_out = string.as_bytes(sw_tail.text^);
    if !sw_tail.truncated || tail_out.len() > 4000 || tail_out.len() < 3990 {
        return 6;
    }
    if (tail_out[0] & 192u8) == 128u8 || !is_valid_utf8_bytes(tail_out) {
        return 7;
    }
    if sw_tail.window_end_byte != full.len() {
        return 8;
    }
    if !slice_eq(tail_out, i64(sw_tail.anchor), i64(sw_tail.cursor), "【尾部定位】") {
        return 9;
    }

    // 3. Oversized selection (>4000 bytes: anchor=0, cursor=5616): output <= 4000, valid UTF-8, anchor clamped cleanly
    let sw_wide = zlinux.slice_surrounding_text_4000(full, tail_end, 0);
    let wide_out = string.as_bytes(sw_wide.text^);
    if !sw_wide.truncated || wide_out.len() > 4000 || !is_valid_utf8_bytes(wide_out) {
        return 10;
    }
    if sw_wide.anchor != 0 || i64(sw_wide.cursor) != wide_out.len() {
        return 11;
    }

    // 4. End-to-end wire verification over AF_UNIX socketpair for >5000B Chinese text AND password redaction!
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 12; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close(); zlinux.wl_close_fd(server_fd); return 13;
    }
    let ti_id = win.text_input_v3_id;

    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);
    let sid_long = zui_abi.SessionId.new(root, hview, 10u32, 1u64);
    let bind_long = zui_abi.BindingId.new(root, 10u32, 1u64, 1u64);
    var long_session = zui_host.TextSession.open(sid_long, bind_long, full, 1u64, false);
    let _ = long_session.set_selection(
        sid_long,
        long_session.doc_rev,
        1u64,
        zui_host.TextIndexUnit.Utf8Byte,
        mid_start,
        mid_end
    );

    if !win.text_input_enable() || !win.text_input_sync_from_session(long_session^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 14;
    }
    var srv_rx: Vec<u8> = Vec.new();
    let n_long = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    if n_long <= 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 15;
    }
    var saw_long_surr = false;
    {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if oid == ti_id && op == 3u32 && sz >= 16 && off + sz <= buf.len() {
                var is_null = false;
                var txt = string.empty();
                let after_s = zlinux.wl_decode_wire_str(buf, off + 8, off + sz, is_null~, txt~);
                if after_s >= 0 && after_s + 8 == off + sz && !is_null {
                    let cur = zlinux.wl_read_wire_i32_le(buf, after_s);
                    let anc = zlinux.wl_read_wire_i32_le(buf, after_s + 4);
                    let tbs = string.as_bytes(txt^);
                    if tbs.len() <= 4000
                        && is_valid_utf8_bytes(tbs)
                        && slice_eq(tbs, i64(anc), i64(cur), "【中段定位】")
                    {
                        saw_long_surr = true;
                    }
                }
            }
            off += sz;
        }
    }
    if !saw_long_surr {
        win.close(); zlinux.wl_close_fd(server_fd); return 16;
    }

    // Password session MUST redact surrounding_text to "" (cursor=0, anchor=0) and set password purpose!
    let sid_pw = zui_abi.SessionId.new(root, hview, 11u32, 2u64);
    let bind_pw = zui_abi.BindingId.new(root, 11u32, 2u64, 2u64);
    var pw_session = zui_host.TextSession.open(sid_pw, bind_pw, "绝密口令Secret123!", 1u64, true);
    if !win.text_input_sync_from_session(pw_session^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 17;
    }
    srv_rx.clear();
    let n_pw = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100);
    if n_pw <= 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 18;
    }
    var saw_pw_redacted_surr = false;
    var saw_pw_purpose = false;
    {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if oid == ti_id && op == 3u32 && sz >= 16 && off + sz <= buf.len() {
                var is_null = false;
                var txt = string.empty();
                let after_s = zlinux.wl_decode_wire_str(buf, off + 8, off + sz, is_null~, txt~);
                if after_s >= 0 && after_s + 8 == off + sz && !is_null {
                    let cur = zlinux.wl_read_wire_i32_le(buf, after_s);
                    let anc = zlinux.wl_read_wire_i32_le(buf, after_s + 4);
                    if bytes_eq(string.as_bytes(txt^), "") && cur == 0 && anc == 0 {
                        saw_pw_redacted_surr = true;
                    }
                }
            } else if oid == ti_id && op == 5u32 && sz == 16 && off + sz <= buf.len() {
                let purp = zlinux.wl_read_wire_u32_le(buf, off + 12);
                if purp == zlinux.wl_ti_purpose_password() {
                    saw_pw_purpose = true;
                }
            }
            off += sz;
        }
    }
    win.close();
    zlinux.wl_close_fd(server_fd);
    if !saw_pw_redacted_surr || !saw_pw_purpose {
        return 19;
    }
    return 0;
}

pub fn test_w3_wayland_live_weston_text_input_probe() -> i32 {
    let rt_probe = zlinux.probe_linux_runtime();
    if !rt_probe.wayland_display_env_set {
        return 0;
    }
    var win = zlinux.WaylandLiveWindow.open("ZUI W3 TextInput Live Probe", 640, 480) match {
        Option.Some(w) => w,
        Option.None() => { return 1; }
    };
    let ti_probe = win.probe_text_input_capability();
    if !ti_probe.connected || ti_probe.protocol_errors != 0u64 {
        win.close();
        return 2;
    }
    // If the live compositor advertises zwp_text_input_manager_v3, verify binding & zero protocol errors!
    if ti_probe.v3_advertised {
        if !ti_probe.v3_bound {
            win.close();
            return 3;
        }
        if ti_probe.v3_object_created {
            if !win.text_input_enable() { win.close(); return 4; }
            if !win.text_input_set_cursor_rectangle(24, 32, 2, 18) { win.close(); return 5; }
            if !win.text_input_commit() { win.close(); return 6; }
            if !win.roundtrip() || win.protocol_errors_count != 0u64 { win.close(); return 7; }
        }
    }
    win.close();
    if win.protocol_errors_count != 0u64 { return 8; }
    return 0;
}

pub fn test_w3_atspi_env_probe_and_real_unix_abstract_socket_probe() -> i32 {
    // 1. Live environment probe MUST NEVER crash in headless CI (with or without AT-SPI/DBus daemon).
    let env_probe = zlinux.probe_atspi_bus();
    if !env_probe.atspi_env_set && !env_probe.session_bus_env_set && env_probe.socket_reachable {
        return 1;
    }

    // 2. Verify D-Bus Unix transport address parser (path, abstract, guid, semicolon fallback, %XX escape).
    var is_abs = false;
    var parsed_path = string.empty();
    if !zlinux.dbus_parse_unix_address("unix:path=/run/user/1000/at-spi/bus_0,guid=abc123", is_abs~, parsed_path~) {
        return 2;
    }
    if is_abs || !bytes_eq(string.as_bytes(parsed_path^), "/run/user/1000/at-spi/bus_0") {
        return 3;
    }
    if !zlinux.dbus_parse_unix_address("tcp:host=127.0.0.1;unix:abstract=/tmp/dbus-zui%20bus,guid=def", is_abs~, parsed_path~) {
        return 4;
    }
    if !is_abs || !bytes_eq(string.as_bytes(parsed_path^), "/tmp/dbus-zui bus") {
        return 5;
    }

    // 3. Nonexistent socket path -> socket_reachable == false cleanly.
    let miss = zlinux.probe_dbus_unix_address("unix:path=/tmp/zui-w3-nonexistent-atspi-999999");
    if miss.socket_reachable || miss.selected_is_abstract {
        return 6;
    }

    // 4. Real Linux abstract AF_UNIX listener -> connect(2) probe succeeds -> close -> fails cleanly!
    let abs_name = "/tmp/zui-w3-atspi-abstract-probe";
    let abs_fd = zlinux.dbus_create_test_unix_listener(true, abs_name);
    if abs_fd < 0 { return 7; }
    let abs_hit = zlinux.probe_dbus_unix_address("unix:abstract=/tmp/zui-w3-atspi-abstract-probe,guid=0001");
    zlinux.wl_close_fd(abs_fd);
    if !abs_hit.socket_reachable || !abs_hit.selected_is_abstract || abs_hit.last_errno != 0 {
        return 8;
    }
    let abs_after = zlinux.probe_dbus_unix_address("unix:abstract=/tmp/zui-w3-atspi-abstract-probe,guid=0001");
    if abs_after.socket_reachable {
        return 9;
    }

    // 5. Real Linux filesystem AF_UNIX listener -> connect(2) probe succeeds -> close+unlink -> fails cleanly!
    let fs_path = "/tmp/zui-w3-atspi-fs-probe.sock";
    let fs_fd = zlinux.dbus_create_test_unix_listener(false, fs_path);
    if fs_fd < 0 { return 10; }
    let fs_hit = zlinux.probe_dbus_unix_address("unix:path=/tmp/zui-w3-atspi-fs-probe.sock,guid=0002");
    zlinux.wl_close_fd(fs_fd);
    zlinux.dbus_unlink_path(fs_path);
    if !fs_hit.socket_reachable || fs_hit.selected_is_abstract || fs_hit.last_errno != 0 {
        return 11;
    }
    let fs_after = zlinux.probe_dbus_unix_address("unix:path=/tmp/zui-w3-atspi-fs-probe.sock,guid=0002");
    if fs_after.socket_reachable {
        return 12;
    }
    return 0;
}

fn send_and_serve_dbus_call(
    client_fd: i32,
    server_fd: i32,
    atspi: zlinux.AtSpiBridge~,
    tree: zui_host.SemanticsTree^,
    req: zlinux.DbusMessage^
) -> Option<zlinux.DbusMessage> {
    if !zlinux.dbus_send_message(client_fd, req) {
        return Option.<zlinux.DbusMessage>.None();
    }
    if !atspi.serve_one_dbus_call_on_fd(server_fd, tree, 200) {
        return Option.<zlinux.DbusMessage>.None();
    }
    return zlinux.dbus_recv_message(client_fd, 200);
}

pub fn test_w3_atspi_dbus_v1_wire_framing_and_unix_socketpair_loopback() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var tree = zui_host.SemanticsTree.new(root);

    // Populate authentic AT-SPI2 node hierarchy covering all major roles & state flags.
    let b_root = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var f_root = zui_host.SemanticsFlags.default_flags();
    var n_root = zui_host.SemanticsNode.new(1u64, b_root, zui_host.SemanticsRole.Root, "ZUI 主窗口", "", f_root, 0u32, 0u64);
    n_root.has_bounds = true;
    n_root.bounds = zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0);
    tree.push_node(n_root);

    let b_panel = zui_abi.BindingId.new(root, 2u32, 1u64, 1u64);
    tree.push_node(zui_host.SemanticsNode.new(2u64, b_panel, zui_host.SemanticsRole.Panel, "工具栏", "", f_root, 0u32, 1u64));

    let b_btn = zui_abi.BindingId.new(root, 3u32, 1u64, 1u64);
    var f_btn = zui_host.SemanticsFlags.default_flags();
    f_btn.focusable = true;
    var n_btn = zui_host.SemanticsNode.new(
        3u64, b_btn, zui_host.SemanticsRole.Button, "提交表单", "", f_btn,
        zui_host.act_click() | zui_host.act_focus(), 2u64
    );
    n_btn.has_bounds = true;
    n_btn.bounds = zui_abi.RectF.new(20.0, 30.0, 120.0, 36.0);
    tree.push_node(n_btn);

    let b_chk = zui_abi.BindingId.new(root, 4u32, 1u64, 1u64);
    var f_chk = zui_host.SemanticsFlags.default_flags();
    f_chk.focusable = true;
    f_chk.checked = true;
    var n_chk = zui_host.SemanticsNode.new(
        4u64, b_chk, zui_host.SemanticsRole.Checkbox, "启用输入法", "", f_chk,
        zui_host.act_toggle() | zui_host.act_focus(), 2u64
    );
    n_chk.has_bounds = true;
    n_chk.bounds = zui_abi.RectF.new(20.0, 76.0, 140.0, 24.0);
    tree.push_node(n_chk);

    let b_tog = zui_abi.BindingId.new(root, 5u32, 1u64, 1u64);
    tree.push_node(zui_host.SemanticsNode.new(
        5u64, b_tog, zui_host.SemanticsRole.Button, "深色主题", "", f_chk,
        zui_host.act_toggle(), 2u64
    ));

    let b_txt = zui_abi.BindingId.new(root, 6u32, 1u64, 1u64);
    var f_txt = zui_host.SemanticsFlags.default_flags();
    f_txt.focusable = true;
    f_txt.focused = true;
    var n_txt = zui_host.SemanticsNode.new(
        6u64, b_txt, zui_host.SemanticsRole.TextInput, "搜索框", "初始", f_txt,
        zui_host.act_set_value() | zui_host.act_focus(), 2u64
    );
    n_txt.has_bounds = true;
    n_txt.bounds = zui_abi.RectF.new(20.0, 110.0, 260.0, 32.0);
    tree.push_node(n_txt);

    let b_sld = zui_abi.BindingId.new(root, 7u32, 1u64, 1u64);
    tree.push_node(zui_host.SemanticsNode.new(
        7u64, b_sld, zui_host.SemanticsRole.Panel, "音量滑块", "0.5", f_btn,
        zui_host.act_set_value(), 2u64
    ));

    let b_lbl = zui_abi.BindingId.new(root, 8u32, 1u64, 1u64);
    var f_lbl = zui_host.SemanticsFlags.default_flags();
    f_lbl.read_only = true;
    tree.push_node(zui_host.SemanticsNode.new(
        8u64, b_lbl, zui_host.SemanticsRole.Status, "状态标签", "", f_lbl, 0u32, 1u64
    ));

    let b_list = zui_abi.BindingId.new(root, 9u32, 1u64, 1u64);
    tree.push_node(zui_host.SemanticsNode.new(
        9u64, b_list, zui_host.SemanticsRole.List, "事件列表", "", f_root, 0u32, 1u64
    ));
    let b_item = zui_abi.BindingId.new(root, 10u32, 1u64, 1u64);
    var f_item = zui_host.SemanticsFlags.default_flags();
    f_item.selected = true;
    tree.push_node(zui_host.SemanticsNode.new(
        10u64, b_item, zui_host.SemanticsRole.ListItem, "条目 #1", "", f_item, zui_host.act_click(), 9u64
    ));

    let b_dis = zui_abi.BindingId.new(root, 11u32, 1u64, 1u64);
    var f_dis = zui_host.SemanticsFlags.default_flags();
    f_dis.enabled = false;
    tree.push_node(zui_host.SemanticsNode.new(
        11u64, b_dis, zui_host.SemanticsRole.Button, "禁用按钮", "", f_dis, zui_host.act_click(), 2u64
    ));

    let summary = tree.publish_snapshot();
    var atspi = zlinux.AtSpiBridge.new(root);
    atspi.sync_from_tree(tree^, summary);
    if atspi.node_count() != 11 { return 1; }

    // Real AF_UNIX SOCK_STREAM socketpair for D-Bus v1 binary wire framing loopback!
    let (c_fd, s_fd) = zlinux.wl_create_unix_socketpair();
    if c_fd < 0 || s_fd < 0 { return 2; }

    // Helper checks: verify exact AT-SPI2 roles over real D-Bus v1 binary frames!
    let role_checks: [u64; 10] = [1u64, 2u64, 3u64, 4u64, 5u64, 6u64, 7u64, 8u64, 9u64, 10u64];
    let expected_roles: [u32; 10] = [
        zlinux.atspi_role_frame(),
        zlinux.atspi_role_panel(),
        zlinux.atspi_role_push_button(),
        zlinux.atspi_role_check_box(),
        zlinux.atspi_role_toggle_button(),
        zlinux.atspi_role_text(),
        zlinux.atspi_role_slider(),
        zlinux.atspi_role_label(),
        zlinux.atspi_role_list(),
        zlinux.atspi_role_list_item(),
    ];
    var ser: u32 = 1u32;
    var ri: i64 = 0;
    while ri < 10 {
        let p = zlinux.build_atspi_object_path(role_checks[ri]);
        let req = zlinux.DbusMessage.method_call(
            ser, string.as_bytes(p^), "org.a11y.atspi.Accessible", "GetRole", "", Vec.new()
        );
        let rep = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req^) match {
            Option.Some(m) => m,
            Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 3; }
        };
        if rep.msg_type != zlinux.dbus_msg_type_method_return() || rep.reply_serial != ser {
            zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 4;
        }
        var got_role: u32 = 0u32;
        if zlinux.dbus_read_u32(rep.body.as_slice(), 0, rep.body.len(), got_role~) < 0 || got_role != expected_roles[ri] {
            zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 5;
        }
        ser += 1u32;
        ri += 1;
    }

    // Verify GetName (UTF-8 Chinese) & GetChildCount on toolbar (node 2 -> 6 children: 3,4,5,6,7,11).
    let req_name = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/3", "org.a11y.atspi.Accessible", "GetName", "", Vec.new()
    );
    let rep_name = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_name^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 6; }
    };
    var got_name = string.empty();
    if zlinux.dbus_read_str(rep_name.body.as_slice(), 0, rep_name.body.len(), got_name~) < 0
        || !bytes_eq(string.as_bytes(got_name^), "提交表单")
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 7;
    }
    ser += 1u32;

    let req_cc = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/2", "org.a11y.atspi.Accessible", "GetChildCount", "", Vec.new()
    );
    let rep_cc = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_cc^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 8; }
    };
    var got_cc: i32 = 0;
    if zlinux.dbus_read_i32(rep_cc.body.as_slice(), 0, rep_cc.body.len(), got_cc~) < 0 || got_cc != 6 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 9;
    }
    ser += 1u32;

    // Verify GetState `au` bitset on focused editable TextInput (node 6) & checked Checkbox (node 4).
    let req_st_txt = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/6", "org.a11y.atspi.Accessible", "GetState", "", Vec.new()
    );
    let rep_st_txt = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_st_txt^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 10; }
    };
    var words_txt: Vec<u32> = Vec.new();
    if zlinux.dbus_read_u32_array(rep_st_txt.body.as_slice(), 0, rep_st_txt.body.len(), words_txt~) < 0 || words_txt.len() != 2 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 11;
    }
    let bits_txt = u64(words_txt.as_slice()[0]) | (u64(words_txt.as_slice()[1]) << 32u64);
    let want_txt = zlinux.atspi_state_enabled()
        | zlinux.atspi_state_sensitive()
        | zlinux.atspi_state_visible()
        | zlinux.atspi_state_showing()
        | zlinux.atspi_state_focusable()
        | zlinux.atspi_state_focused()
        | zlinux.atspi_state_editable();
    if (bits_txt & want_txt) != want_txt || (bits_txt & zlinux.atspi_state_defunct()) != 0u64 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 12;
    }
    ser += 1u32;

    let req_st_chk = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/4", "org.a11y.atspi.Accessible", "GetState", "", Vec.new()
    );
    let rep_st_chk = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_st_chk^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 13; }
    };
    var words_chk: Vec<u32> = Vec.new();
    if zlinux.dbus_read_u32_array(rep_st_chk.body.as_slice(), 0, rep_st_chk.body.len(), words_chk~) < 0 || words_chk.len() != 2 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 14;
    }
    let bits_chk = u64(words_chk.as_slice()[0]) | (u64(words_chk.as_slice()[1]) << 32u64);
    if (bits_chk & zlinux.atspi_state_checked()) == 0u64 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 15;
    }
    ser += 1u32;

    // Action.DoAction(0) on live enabled button (node 3) -> Accepted (true)!
    var do_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_i32(do_body~, 0);
    let req_act_ok = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/3", "org.a11y.atspi.Action", "DoAction", "i", do_body
    );
    let rep_act_ok = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_act_ok^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 16; }
    };
    var act_b = false;
    if rep_act_ok.msg_type != zlinux.dbus_msg_type_method_return()
        || zlinux.dbus_read_bool(rep_act_ok.body.as_slice(), 0, rep_act_ok.body.len(), act_b~) < 0
        || !act_b
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 17;
    }
    ser += 1u32;

    // Action.DoAction(0) on DISABLED button (node 11) -> ERROR org.a11y.atspi.Error.Disabled!
    var do_dis_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_i32(do_dis_body~, 0);
    let req_act_dis = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/11", "org.a11y.atspi.Action", "DoAction", "i", do_dis_body
    );
    let rep_act_dis = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_act_dis^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 18; }
    };
    if rep_act_dis.msg_type != zlinux.dbus_msg_type_error()
        || !bytes_eq(string.as_bytes(rep_act_dis.error_name^), "org.a11y.atspi.Error.Disabled")
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 19;
    }
    ser += 1u32;

    // Component.GrabFocus + Component.GetExtents on node 3!
    let req_gf = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/3", "org.a11y.atspi.Component", "GrabFocus", "", Vec.new()
    );
    let rep_gf = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_gf^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 20; }
    };
    if rep_gf.msg_type != zlinux.dbus_msg_type_method_return() {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 21;
    }
    ser += 1u32;

    var ext_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_u32(ext_body~, 0u32);
    let req_ext = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/3", "org.a11y.atspi.Component", "GetExtents", "u", ext_body
    );
    let rep_ext = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_ext^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 22; }
    };
    var ex: i32 = 0; var ey: i32 = 0; var ew: i32 = 0; var eh: i32 = 0;
    let eb = rep_ext.body.as_slice();
    let e1 = zlinux.dbus_read_i32(eb, 0, eb.len(), ex~);
    let e2 = zlinux.dbus_read_i32(eb, e1, eb.len(), ey~);
    let e3 = zlinux.dbus_read_i32(eb, e2, eb.len(), ew~);
    let e4 = zlinux.dbus_read_i32(eb, e3, eb.len(), eh~);
    if e4 < 0 || ex != 20 || ey != 30 || ew != 120 || eh != 36 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 23;
    }
    ser += 1u32;

    // EditableText.SetTextContents("中文无障碍输入") on node 6!
    var st_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_str(st_body~, "中文无障碍输入");
    let req_et = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/6", "org.a11y.atspi.EditableText", "SetTextContents", "s", st_body
    );
    let rep_et = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_et^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 24; }
    };
    if rep_et.msg_type != zlinux.dbus_msg_type_method_return()
        || !bytes_eq(string.as_bytes(atspi.last_set_text_payload^), "中文无障碍输入")
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 25;
    }
    ser += 1u32;

    // Value.SetCurrentValue(0.75) + GetCurrentValue() on slider (node 7)!
    var val_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_f64(val_body~, 0.75);
    let req_sv = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/7", "org.a11y.atspi.Value", "SetCurrentValue", "d", val_body
    );
    let rep_sv = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_sv^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 26; }
    };
    if rep_sv.msg_type != zlinux.dbus_msg_type_method_return() {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 27;
    }
    ser += 1u32;

    let req_gv = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/7", "org.a11y.atspi.Value", "GetCurrentValue", "", Vec.new()
    );
    let rep_gv = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_gv^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 28; }
    };
    var got_val: f64 = 0.0;
    if zlinux.dbus_read_f64(rep_gv.body.as_slice(), 0, rep_gv.body.len(), got_val~) < 0
        || got_val < 0.749 || got_val > 0.751
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 29;
    }
    ser += 1u32;

    // Rotate tree_gen (HostView swap) -> DoAction MUST return StaleTree error & GetState MUST report DEFUNCT!
    tree.rotate_generation();
    var stale_do_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_i32(stale_do_body~, 0);
    let req_stale = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/3", "org.a11y.atspi.Action", "DoAction", "i", stale_do_body
    );
    let rep_stale = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_stale^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 30; }
    };
    if rep_stale.msg_type != zlinux.dbus_msg_type_error()
        || !bytes_eq(string.as_bytes(rep_stale.error_name^), "org.a11y.atspi.Error.StaleTree")
    {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 31;
    }
    ser += 1u32;

    let req_defunct = zlinux.DbusMessage.method_call(
        ser, "/org/a11y/atspi/accessible/6", "org.a11y.atspi.Accessible", "GetState", "", Vec.new()
    );
    let rep_defunct = send_and_serve_dbus_call(c_fd, s_fd, atspi~, tree^, req_defunct^) match {
        Option.Some(m) => m,
        Option.None() => { zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 32; }
    };
    var words_def: Vec<u32> = Vec.new();
    if zlinux.dbus_read_u32_array(rep_defunct.body.as_slice(), 0, rep_defunct.body.len(), words_def~) < 0 || words_def.len() != 2 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 33;
    }
    let bits_def = u64(words_def.as_slice()[0]) | (u64(words_def.as_slice()[1]) << 32u64);
    if (bits_def & zlinux.atspi_state_defunct()) == 0u64 {
        zlinux.wl_close_fd(c_fd); zlinux.wl_close_fd(s_fd); return 34;
    }

    zlinux.wl_close_fd(c_fd);
    zlinux.wl_close_fd(s_fd);
    if atspi.dispatched_actions_count != 4u64 || atspi.rejected_actions_count != 2u64 {
        return 35;
    }
    return 0;
}

pub fn test_r17_wayland_text_input_v3_delete_surrounding_selection_forward_and_reverse() -> i32 {
    // 1. GPT-6 exact repro (forward selection):
    //    Text "a你b" (UTF-8: 0:'a', 1..4:'你', 4:'b', len=5), selection [1..4) (anchor=1, cursor=4).
    //    Compositor sends enter -> delete_surrounding_text(1, 1) -> commit_string("好") -> done(serial).
    //    Expected: applied == 1, text == "好", caret == byte 3.
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close(); zlinux.wl_close_fd(server_fd); return 2;
    }
    let ti_id = win.text_input_v3_id;

    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);
    let sid_fwd = zui_abi.SessionId.new(root, hview, 71u32, 1u64);
    let bind_fwd = zui_abi.BindingId.new(root, 71u32, 1u64, 1u64);
    var sess_fwd = zui_host.TextSession.open(sid_fwd, bind_fwd, "a你b", 1u64, false);
    let sel_st1 = sess_fwd.set_selection(
        sid_fwd, sess_fwd.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4
    );
    let sel_ok1 = sel_st1 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !sel_ok1 || sess_fwd.sel_anchor_byte != 1 || sess_fwd.sel_active_byte != 4 {
        win.close(); zlinux.wl_close_fd(server_fd); return 3;
    }

    if !win.text_input_enable() || !win.text_input_sync_from_session(sess_fwd^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    var drain: Vec<u8> = Vec.new();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev1: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev1~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev1~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev1~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev1~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev1.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }
    let _ = win.wait_for_event(50);
    let applied_fwd = win.pump_text_input_session(sess_fwd~);
    if applied_fwd != 1 {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    if !bytes_eq(sess_fwd.committed_bytes(), "好")
        || sess_fwd.sel_anchor_byte != 3
        || sess_fwd.sel_active_byte != 3
        || sess_fwd.doc_rev != 2u64
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 7;
    }

    // 2. Reverse selection: "a你b", anchor=4, cursor=1 (reverse selecting "你"),
    //    delete_surrounding_text(1, 1) + commit_string("好") + done -> applied == 1, "好", caret == 3.
    let sid_rev = zui_abi.SessionId.new(root, hview, 72u32, 2u64);
    let bind_rev = zui_abi.BindingId.new(root, 72u32, 2u64, 2u64);
    var sess_rev = zui_host.TextSession.open(sid_rev, bind_rev, "a你b", 1u64, false);
    let sel_st2 = sess_rev.set_selection(
        sid_rev, sess_rev.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 4, 1
    );
    let sel_ok2 = sel_st2 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !sel_ok2 || sess_rev.sel_anchor_byte != 4 || sess_rev.sel_active_byte != 1 {
        win.close(); zlinux.wl_close_fd(server_fd); return 8;
    }
    if !win.text_input_sync_from_session(sess_rev^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 9;
    }
    drain.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev2: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev2~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev2~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev2~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev2.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 10;
    }
    let _ = win.wait_for_event(50);
    let applied_rev = win.pump_text_input_session(sess_rev~);
    win.close();
    zlinux.wl_close_fd(server_fd);
    if applied_rev != 1
        || !bytes_eq(sess_rev.committed_bytes(), "好")
        || sess_rev.sel_anchor_byte != 3
        || sess_rev.sel_active_byte != 3
        || sess_rev.doc_rev != 2u64
    {
        return 11;
    }

    // 3. Also verify LinuxTextInputAdapter.on_done matches identical selection-aware semantics.
    let probe = zlinux.probe_linux_runtime();
    var host = zlinux.WaylandHost.new_desktop_wayland(1u64, 800.0, 600.0, 1.0, probe);
    let sid_ad = host.driver.mint_text_session_id(73u32);
    let bind_ad = zui_abi.BindingId.new(host.driver.root, 73u32, 1u64, 1u64);
    var sess_ad = zui_host.TextSession.open(sid_ad, bind_ad, "a你b", 1u64, false);
    let _ = sess_ad.set_selection(sid_ad, sess_ad.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4);
    host.text_input.enter(sid_ad);
    host.text_input.on_delete_surrounding_text(1, 1);
    host.text_input.on_commit_string("好");
    let st_ad = host.text_input.on_done(1u32, sess_ad~);
    let ok_ad = st_ad match { zui_host.EditStatus.Accepted => true, _ => false };
    if !ok_ad
        || !bytes_eq(sess_ad.committed_bytes(), "好")
        || sess_ad.sel_anchor_byte != 3
        || sess_ad.sel_active_byte != 3
    {
        return 12;
    }
    return 0;
}

pub fn test_r17_wayland_text_input_v3_delete_surrounding_without_commit_preserves_selection() -> i32 {
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close(); zlinux.wl_close_fd(server_fd); return 2;
    }
    let ti_id = win.text_input_v3_id;
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);

    // 1. Forward selection [1..4) on "a你b", delete_surrounding_text(1, 1) only -> "你" selected at [0..3).
    let sid1 = zui_abi.SessionId.new(root, hview, 81u32, 1u64);
    let bind1 = zui_abi.BindingId.new(root, 81u32, 1u64, 1u64);
    var s1 = zui_host.TextSession.open(sid1, bind1, "a你b", 1u64, false);
    let _ = s1.set_selection(sid1, s1.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4);
    if !win.text_input_enable() || !win.text_input_sync_from_session(s1^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 3;
    }
    var drain: Vec<u8> = Vec.new();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev1: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev1~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev1~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_done(ev1~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev1.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    let _ = win.wait_for_event(50);
    let app1 = win.pump_text_input_session(s1~);
    if app1 != 1
        || !bytes_eq(s1.committed_bytes(), "你")
        || s1.sel_anchor_byte != 0
        || s1.sel_active_byte != 3
        || s1.doc_rev != 2u64
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }

    // 2. Reverse selection (anchor=4, active=1) on "a你b", delete_surrounding_text(1, 1) only
    //    -> "你" selected in reverse (anchor=3, active=0).
    let sid2 = zui_abi.SessionId.new(root, hview, 82u32, 2u64);
    let bind2 = zui_abi.BindingId.new(root, 82u32, 2u64, 2u64);
    var s2 = zui_host.TextSession.open(sid2, bind2, "a你b", 1u64, false);
    let _ = s2.set_selection(sid2, s2.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 4, 1);
    if !win.text_input_sync_from_session(s2^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    drain.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev2: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev2~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_done(ev2~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev2.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 7;
    }
    let _ = win.wait_for_event(50);
    let app2 = win.pump_text_input_session(s2~);
    if app2 != 1
        || !bytes_eq(s2.committed_bytes(), "你")
        || s2.sel_anchor_byte != 3
        || s2.sel_active_byte != 0
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 8;
    }

    // 3. Before-only delete_surrounding_text(1, 0) on "a你b" [1..4) -> "你b" with selection [0..3),
    //    then after-only delete_surrounding_text(0, 1) -> "你" with selection [0..3).
    let sid3 = zui_abi.SessionId.new(root, hview, 83u32, 3u64);
    let bind3 = zui_abi.BindingId.new(root, 83u32, 3u64, 3u64);
    var s3 = zui_host.TextSession.open(sid3, bind3, "a你b", 1u64, false);
    let _ = s3.set_selection(sid3, s3.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4);
    if !win.text_input_sync_from_session(s3^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 9;
    }
    drain.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev3: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev3~, ti_id, 1u32, 0u32);
    zlinux.wl_ti_encode_event_done(ev3~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev3.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 10;
    }
    let _ = win.wait_for_event(50);
    let app3 = win.pump_text_input_session(s3~);
    if app3 != 1
        || !bytes_eq(s3.committed_bytes(), "你b")
        || s3.sel_anchor_byte != 0
        || s3.sel_active_byte != 3
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 11;
    }

    var ev4: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev4~, ti_id, 0u32, 1u32);
    zlinux.wl_ti_encode_event_done(ev4~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev4.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 12;
    }
    let _ = win.wait_for_event(50);
    let app4 = win.pump_text_input_session(s3~);
    win.close();
    zlinux.wl_close_fd(server_fd);
    if app4 != 1
        || !bytes_eq(s3.committed_bytes(), "你")
        || s3.sel_anchor_byte != 0
        || s3.sel_active_byte != 3
    {
        return 13;
    }
    return 0;
}

pub fn test_r17_wayland_text_input_v3_preedit_selection_delete_commit_new_preedit_order() -> i32 {
    // Active preedit "pin" on "a你b" with selection [1..4), followed by:
    //   delete_surrounding_text(1, 1) + commit_string("好") + preedit_string("音", 0, 3) + done
    // Expected: old preedit removed cleanly, "a你b" replaced by "好", caret at byte 3,
    //           new preedit "音" active at byte 3 (preedit_replace_start == 3, end == 3).
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close(); zlinux.wl_close_fd(server_fd); return 2;
    }
    let ti_id = win.text_input_v3_id;
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);
    let sid = zui_abi.SessionId.new(root, hview, 91u32, 1u64);
    let bind = zui_abi.BindingId.new(root, 91u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, bind, "a你b", 1u64, false);
    let _ = session.set_selection(sid, session.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4);

    if !win.text_input_enable() || !win.text_input_sync_from_session(session^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 3;
    }
    var drain: Vec<u8> = Vec.new();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    // First set active preedit "pin" over selection [1..4) via wire roundtrip.
    var ev_pre: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev_pre~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_preedit_string(ev_pre~, ti_id, false, "pin", 0, 3);
    zlinux.wl_ti_encode_event_done(ev_pre~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_pre.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    let _ = win.wait_for_event(50);
    let app_pre = win.pump_text_input_session(session~);
    if app_pre != 1
        || !session.preedit_active
        || !bytes_eq(session.preedit_bytes(), "pin")
        || session.preedit_replace_start != 1
        || session.preedit_replace_end != 4
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }

    // Now send delete_surrounding_text(1, 1) + commit_string("好") + preedit_string("音", 0, 3) + done.
    var ev_tx: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev_tx~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev_tx~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_preedit_string(ev_tx~, ti_id, false, "音", 0, 3);
    zlinux.wl_ti_encode_event_done(ev_tx~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev_tx.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    let _ = win.wait_for_event(50);
    let app_tx = win.pump_text_input_session(session~);
    win.close();
    zlinux.wl_close_fd(server_fd);
    if app_tx != 1
        || !bytes_eq(session.committed_bytes(), "好")
        || session.sel_anchor_byte != 3
        || session.sel_active_byte != 3
        || session.doc_rev != 2u64
        || !session.preedit_active
        || !bytes_eq(session.preedit_bytes(), "音")
        || session.preedit_replace_start != 3
        || session.preedit_replace_end != 3
        || session.preedit_cursor_byte != 0
    {
        return 7;
    }
    return 0;
}

pub fn test_r17_wayland_text_input_v3_atomic_utf8_boundary_rejection() -> i32 {
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !setup_text_input_v3_socketpair_win(client_fd, server_fd, win~) {
        win.close(); zlinux.wl_close_fd(server_fd); return 2;
    }
    let ti_id = win.text_input_v3_id;
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hview = zui_abi.HostViewId.new(1u64, 1u64);

    // 1. "你a你b" (0..3:'你', 3:'a', 4..7:'你', 7:'b'), selection [3..4) ("a"), active preedit "pin".
    //    delete_surrounding_text(1, 1) cuts inside first '你' (byte 2) and second '你' (byte 5)
    //    + commit_string("好") -> MUST reject atomically (applied == 0), leaving text, selection,
    //    active preedit, doc_rev, and edit_seq 100% untouched!
    let sid1 = zui_abi.SessionId.new(root, hview, 101u32, 1u64);
    let bind1 = zui_abi.BindingId.new(root, 101u32, 1u64, 1u64);
    var s1 = zui_host.TextSession.open(sid1, bind1, "你a你b", 1u64, false);
    let _ = s1.set_selection(sid1, s1.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 3, 4);
    let _ = s1.set_preedit(sid1, s1.doc_rev, 2u64, "pin", 3);
    let rev1_before = s1.doc_rev;
    let eseq1_before = s1.edit_seq;

    if !win.text_input_enable() || !win.text_input_sync_from_session(s1^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 3;
    }
    var drain: Vec<u8> = Vec.new();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev1: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_enter(ev1~, ti_id, 5u32);
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev1~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev1~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev1~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev1.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    let _ = win.wait_for_event(50);
    let app1 = win.pump_text_input_session(s1~);
    if app1 != 0
        || !bytes_eq(s1.committed_bytes(), "你a你b")
        || s1.sel_anchor_byte != 3
        || s1.sel_active_byte != 4
        || !s1.preedit_active
        || !bytes_eq(s1.preedit_bytes(), "pin")
        || s1.doc_rev != rev1_before
        || s1.edit_seq != eseq1_before
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }

    // 2. Valid before_length + invalid after_length (must NEVER half-delete before-bytes!):
    //    "a你b" with caret at byte 1 ([1..1)): before=1 ("a", valid!) and after=1 (byte 2 inside '你', invalid!).
    let sid2 = zui_abi.SessionId.new(root, hview, 102u32, 2u64);
    let bind2 = zui_abi.BindingId.new(root, 102u32, 2u64, 2u64);
    var s2 = zui_host.TextSession.open(sid2, bind2, "a你b", 1u64, false);
    let _ = s2.set_selection(sid2, s2.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 1);
    let _ = s2.set_preedit(sid2, s2.doc_rev, 2u64, "pin", 3);
    let rev2_before = s2.doc_rev;
    let eseq2_before = s2.edit_seq;
    if !win.text_input_sync_from_session(s2^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    drain.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev2: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev2~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev2~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev2~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev2.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 7;
    }
    let _ = win.wait_for_event(50);
    let app2 = win.pump_text_input_session(s2~);
    if app2 != 0
        || !bytes_eq(s2.committed_bytes(), "a你b")
        || s2.sel_anchor_byte != 1
        || s2.sel_active_byte != 1
        || !s2.preedit_active
        || !bytes_eq(s2.preedit_bytes(), "pin")
        || s2.doc_rev != rev2_before
        || s2.edit_seq != eseq2_before
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 8;
    }

    // 3. Valid delete + valid commit + invalid preedit cursor boundary (cursor_begin=1 inside 3B '音')
    //    AND out-of-range delete_surrounding_text underflow/overflow -> BOTH rejected atomically!
    let sid3 = zui_abi.SessionId.new(root, hview, 103u32, 3u64);
    let bind3 = zui_abi.BindingId.new(root, 103u32, 3u64, 3u64);
    var s3 = zui_host.TextSession.open(sid3, bind3, "a你b", 1u64, false);
    let _ = s3.set_selection(sid3, s3.doc_rev, 1u64, zui_host.TextIndexUnit.Utf8Byte, 1, 4);
    let rev3_before = s3.doc_rev;
    if !win.text_input_sync_from_session(s3^, 1u64, 0u32, 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 9;
    }
    drain.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, drain~, 50);

    var ev3: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev3~, ti_id, 1u32, 1u32);
    zlinux.wl_ti_encode_event_commit_string(ev3~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_preedit_string(ev3~, ti_id, false, "音", 1, 3);
    zlinux.wl_ti_encode_event_done(ev3~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev3.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 10;
    }
    let _ = win.wait_for_event(50);
    let app3 = win.pump_text_input_session(s3~);
    if app3 != 0
        || !bytes_eq(s3.committed_bytes(), "a你b")
        || s3.sel_anchor_byte != 1
        || s3.sel_active_byte != 4
        || s3.doc_rev != rev3_before
    {
        win.close(); zlinux.wl_close_fd(server_fd); return 11;
    }

    // Underflow (before=2 > sel_lo=1) & overflow (after=2 > doc_len-sel_hi=1) rejected atomically.
    var ev4: Vec<u8> = Vec.new();
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev4~, ti_id, 2u32, 0u32);
    zlinux.wl_ti_encode_event_commit_string(ev4~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev4~, ti_id, win.text_input_commit_serial);
    zlinux.wl_ti_encode_event_delete_surrounding_text(ev4~, ti_id, 0u32, 2u32);
    zlinux.wl_ti_encode_event_commit_string(ev4~, ti_id, false, "好");
    zlinux.wl_ti_encode_event_done(ev4~, ti_id, win.text_input_commit_serial);
    if !zlinux.wl_send_wire_packet(server_fd, ev4.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 12;
    }
    let _ = win.wait_for_event(50);
    let app4 = win.pump_text_input_session(s3~);
    win.close();
    zlinux.wl_close_fd(server_fd);
    if app4 != 0
        || !bytes_eq(s3.committed_bytes(), "a你b")
        || s3.sel_anchor_byte != 1
        || s3.sel_active_byte != 4
        || s3.doc_rev != rev3_before
    {
        return 13;
    }
    return 0;
}

pub fn test_r22_w3_wayland_data_device_scm_rights_clipboard_roundtrip_cap_and_revocation() -> i32 {
    let (client_fd, server_fd) = zlinux.wl_create_unix_socketpair();
    if client_fd < 0 || server_fd < 0 { return 1; }
    var win = zlinux.WaylandLiveWindow.attach_connected_socket_for_registry_test(client_fd, 800, 600);
    if !win.send_get_registry() {
        win.close(); zlinux.wl_close_fd(server_fd); return 2;
    }
    var srv_rx: Vec<u8> = Vec.new();
    var srv_fds: Vec<i32> = Vec.new();
    if zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100) <= 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 3;
    }

    // 1. Server advertises wl_compositor, wl_seat, wl_data_device_manager v3
    var globals_pkt: Vec<u8> = Vec.new();
    zlinux.wl_encode_event_registry_global(globals_pkt~, 1u32, "wl_compositor", 4u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 5u32, "wl_seat", 5u32);
    zlinux.wl_encode_event_registry_global(globals_pkt~, 9u32, "wl_data_device_manager", 3u32);
    if !zlinux.wl_send_wire_packet(server_fd, globals_pkt.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 4;
    }
    let _ = win.wait_for_event(50);
    if !win.has_data_device() || win.data_device_manager_id == 0u32 || win.data_device_id == 0u32 {
        win.close(); zlinux.wl_close_fd(server_fd); return 5;
    }
    let cap = win.probe_data_device_capability();
    if !cap.connected || !cap.manager_advertised || !cap.manager_bound || !cap.data_device_created || cap.protocol_errors != 0u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 6;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    // 2. Serial gate: serial == 0 MUST be rejected!
    if win.clipboard_set_selection("高刷新渲染剪贴板", 0u32) {
        win.close(); zlinux.wl_close_fd(server_fd); return 7;
    }

    // 3. Real wl_data_source.send(mime, fd [SCM_RIGHTS]) -> writes "高刷新渲染剪贴板" to pipe and closes fd!
    var driver = zui_host.HostDriver.new_with_caps(
        1u64, 800.0, 600.0, 1.0, zui_abi.HostCapabilities.desktop_wayland()
    );
    let gesture = driver.mint_gesture_token(1000u64);
    let w_rcpt = win.clipboard_write_async(driver~, gesture, 10u64, 1u32, 1u64, "高刷新渲染剪贴板", 77u32);
    let w_ok = w_rcpt.status match { zui_host.ServiceStatus.Fulfilled => true, _ => false };
    if !w_ok || win.data_source_id == 0u32 {
        win.close(); zlinux.wl_close_fd(server_fd); return 8;
    }
    let src_id = win.data_source_id;
    let dev_id = win.data_device_id;
    let mgr_id = win.data_device_manager_id;

    // Verify server received create_data_source + offer("text/plain;charset=utf-8") + set_selection(src_id, 77)
    srv_rx.clear();
    if zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 100) <= 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 9;
    }
    var saw_create_src = false;
    var saw_offer_utf8 = false;
    var saw_set_sel = false;
    {
        let buf = srv_rx.as_slice();
        var off: i64 = 0;
        while off + 8 <= buf.len() {
            let oid = zlinux.wl_read_wire_u32_le(buf, off);
            let w1 = zlinux.wl_read_wire_u32_le(buf, off + 4);
            let sz = i64(w1 >> 16u32);
            let op = w1 & 65535u32;
            if sz < 8 || off + sz > buf.len() { break; }
            if oid == mgr_id && op == 0u32 && sz == 12 {
                if zlinux.wl_read_wire_u32_le(buf, off + 8) == src_id { saw_create_src = true; }
            } else if oid == src_id && op == 0u32 && sz >= 12 {
                var is_null = false;
                var m = string.empty();
                let _ = zlinux.wl_decode_wire_str(buf, off + 8, off + sz, is_null~, m~);
                if !is_null && bytes_eq(string.as_bytes(m^), "text/plain;charset=utf-8") {
                    saw_offer_utf8 = true;
                }
            } else if oid == dev_id && op == 1u32 && sz == 16 {
                let sid = zlinux.wl_read_wire_u32_le(buf, off + 8);
                let ser = zlinux.wl_read_wire_u32_le(buf, off + 12);
                if sid == src_id && ser == 77u32 { saw_set_sel = true; }
            }
            off += sz;
        }
    }
    if !saw_create_src || !saw_offer_utf8 || !saw_set_sel {
        win.close(); zlinux.wl_close_fd(server_fd); return 10;
    }

    // Server creates a real kernel pipe and sends wl_data_source.send("text/plain;charset=utf-8", write_fd) via SCM_RIGHTS!
    let (srv_pipe_r, srv_pipe_w) = zlinux.wl_pipe2_nonblock();
    if srv_pipe_r < 0 || srv_pipe_w < 0 {
        win.close(); zlinux.wl_close_fd(server_fd); return 11;
    }
    var send_ev: Vec<u8> = Vec.new();
    zlinux.wl_dd_encode_event_source_send(send_ev~, src_id, "text/plain;charset=utf-8");
    let sent_ev = zlinux.wl_send_wire_packet_with_fd(server_fd, send_ev.as_slice(), srv_pipe_w);
    zlinux.wl_close_fd(srv_pipe_w); // Close server's write end so client close triggers EOF!
    if !sent_ev {
        zlinux.wl_close_fd(srv_pipe_r); win.close(); zlinux.wl_close_fd(server_fd); return 12;
    }
    let _ = win.wait_for_event(50);
    let (rd_st, rd_bytes) = zlinux.wl_read_fd_all_bounded(srv_pipe_r, 4096, 200);
    zlinux.wl_close_fd(srv_pipe_r);
    if rd_st != 0 || !bytes_eq(rd_bytes.as_slice(), "高刷新渲染剪贴板") || win.clipboard_sends_completed_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 13;
    }

    // Server sends wl_data_source.cancelled() -> client destroys source cleanly!
    var cancel_ev: Vec<u8> = Vec.new();
    zlinux.wl_dd_encode_event_source_cancelled(cancel_ev~, src_id);
    if !zlinux.wl_send_wire_packet(server_fd, cancel_ev.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 14;
    }
    let _ = win.wait_for_event(50);
    if win.data_source_id != 0u32 || win.clipboard_source_cancelled_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 15;
    }
    srv_rx.clear();
    let _ = zlinux.wl_recv_wire_bytes_poll(server_fd, srv_rx~, 50);

    // 4. Real wl_data_offer.receive(mime, write_fd [SCM_RIGHTS]) roundtrip of "高刷新渲染剪贴板"!
    let offer_id: u32 = 4278190081u32; // 0xFF000001 server-allocated offer id
    var offer_ev: Vec<u8> = Vec.new();
    zlinux.wl_dd_encode_event_data_offer(offer_ev~, dev_id, offer_id);
    zlinux.wl_dd_encode_event_offer_mime(offer_ev~, offer_id, "text/plain;charset=utf-8");
    zlinux.wl_dd_encode_event_selection(offer_ev~, dev_id, offer_id);
    if !zlinux.wl_send_wire_packet(server_fd, offer_ev.as_slice()) {
        win.close(); zlinux.wl_close_fd(server_fd); return 16;
    }
    let _ = win.wait_for_event(50);
    if win.selection_offer_id != offer_id || !win.selection_offers_utf8_charset {
        win.close(); zlinux.wl_close_fd(server_fd); return 17;
    }

    let (r_rcpt, r_tok) = win.clipboard_request_read_async(driver~, gesture, 20u64, 2u32, 1u64, 4096);
    let r_pend = r_rcpt.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !r_pend || r_tok == 0u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 18;
    }
    srv_rx.clear();
    srv_fds.clear();
    if zlinux.wl_recv_wire_bytes_with_fds_poll(server_fd, srv_rx~, srv_fds~, 100) <= 0 || srv_fds.len() != 1 {
        var fi: i64 = 0;
        while fi < srv_fds.len() { zlinux.wl_close_fd(srv_fds.as_slice()[fi]); fi += 1; }
        win.close(); zlinux.wl_close_fd(server_fd); return 19;
    }
    let recv_write_fd = srv_fds.as_slice()[0];
    if !zlinux.wl_write_fd_bounded(recv_write_fd, "高刷新渲染剪贴板", 200) {
        zlinux.wl_close_fd(recv_write_fd); win.close(); zlinux.wl_close_fd(server_fd); return 20;
    }
    zlinux.wl_close_fd(recv_write_fd);

    let pumped1 = win.clipboard_pump_reads(driver~, 100);
    if pumped1 != 1 || win.clipboard_reads_fulfilled_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 21;
    }
    let got_clip = driver.services.read_fulfilled_bytes(r_rcpt.ticket) match {
        Option.Some(s) => s,
        Option.None() => { win.close(); zlinux.wl_close_fd(server_fd); return 22; }
    };
    if !bytes_eq(string.as_bytes(got_clip^), "高刷新渲染剪贴板") {
        win.close(); zlinux.wl_close_fd(server_fd); return 23;
    }

    // 5. Oversized payload cap (max_bytes = 16, sender writes 48 bytes -> rejected cleanly!)
    let (over_rcpt, over_tok) = win.clipboard_request_read_async(driver~, gesture, 21u64, 3u32, 1u64, 16);
    if over_tok == 0u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 24;
    }
    srv_rx.clear();
    srv_fds.clear();
    if zlinux.wl_recv_wire_bytes_with_fds_poll(server_fd, srv_rx~, srv_fds~, 100) <= 0 || srv_fds.len() != 1 {
        var fi: i64 = 0;
        while fi < srv_fds.len() { zlinux.wl_close_fd(srv_fds.as_slice()[fi]); fi += 1; }
        win.close(); zlinux.wl_close_fd(server_fd); return 25;
    }
    let over_wfd = srv_fds.as_slice()[0];
    let _ = zlinux.wl_write_fd_bounded(over_wfd, "高刷新渲染剪贴板高刷新渲染剪贴板", 200);
    zlinux.wl_close_fd(over_wfd);
    let pumped_over = win.clipboard_pump_reads(driver~, 100);
    let over_denied = driver.services.poll_status(over_rcpt.ticket) match {
        zui_host.ServiceStatus.DeniedPermission => true,
        _ => false,
    };
    if pumped_over != 0 || !over_denied || win.clipboard_oversized_rejected_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 26;
    }

    // 6. Dead-scope token cancellation: revoke owner_gen=42 BEFORE late pipe payload arrives -> discarded!
    let (dead_rcpt, dead_tok) = win.clipboard_request_read_async(driver~, gesture, 42u64, 4u32, 1u64, 4096);
    if dead_tok == 0u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 27;
    }
    srv_rx.clear();
    srv_fds.clear();
    if zlinux.wl_recv_wire_bytes_with_fds_poll(server_fd, srv_rx~, srv_fds~, 100) <= 0 || srv_fds.len() != 1 {
        var fi: i64 = 0;
        while fi < srv_fds.len() { zlinux.wl_close_fd(srv_fds.as_slice()[fi]); fi += 1; }
        win.close(); zlinux.wl_close_fd(server_fd); return 28;
    }
    let dead_wfd = srv_fds.as_slice()[0];
    // Revoke scope while pipe is still open and empty!
    win.clipboard_revoke_scope(driver~, 42u64);
    // Late compositor payload arrives after scope died!
    let _ = zlinux.wl_write_fd_bounded(dead_wfd, "已撤销作用域迟到数据", 200);
    zlinux.wl_close_fd(dead_wfd);
    let pumped_dead = win.clipboard_pump_reads(driver~, 100);
    let dead_revoked = driver.services.poll_status(dead_rcpt.ticket) match {
        zui_host.ServiceStatus.Revoked => true,
        _ => false,
    };
    if pumped_dead != 0 || !dead_revoked || win.clipboard_discarded_revoked_count != 1u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 29;
    }
    driver.services.read_fulfilled_bytes(dead_rcpt.ticket) match {
        Option.None() => {}
        Option.Some(_) => { win.close(); zlinux.wl_close_fd(server_fd); return 30; }
    };

    // 7. RootId revocation discarding late pipe payload cleanly!
    let (root_rcpt, root_tok) = win.clipboard_request_read_async(driver~, gesture, 99u64, 5u32, 1u64, 4096);
    if root_tok == 0u64 {
        win.close(); zlinux.wl_close_fd(server_fd); return 31;
    }
    srv_rx.clear();
    srv_fds.clear();
    if zlinux.wl_recv_wire_bytes_with_fds_poll(server_fd, srv_rx~, srv_fds~, 100) <= 0 || srv_fds.len() != 1 {
        var fi: i64 = 0;
        while fi < srv_fds.len() { zlinux.wl_close_fd(srv_fds.as_slice()[fi]); fi += 1; }
        win.close(); zlinux.wl_close_fd(server_fd); return 32;
    }
    let root_wfd = srv_fds.as_slice()[0];
    let root_id = driver.root;
    win.clipboard_revoke_root(driver~, root_id);
    let _ = zlinux.wl_write_fd_bounded(root_wfd, "根节点销毁后迟到数据", 200);
    zlinux.wl_close_fd(root_wfd);
    let pumped_root = win.clipboard_pump_reads(driver~, 100);
    let root_revoked = driver.services.poll_status(root_rcpt.ticket) match {
        zui_host.ServiceStatus.Revoked => true,
        _ => false,
    };
    win.close();
    zlinux.wl_close_fd(server_fd);
    if pumped_root != 0 || !root_revoked || win.clipboard_discarded_revoked_count != 2u64 || win.protocol_errors_count != 0u64 {
        return 33;
    }
    return 0;
}

pub fn test_r22_w3_wayland_live_weston_data_device_probe() -> i32 {
    let rt_probe = zlinux.probe_linux_runtime();
    if !rt_probe.wayland_display_env_set {
        return 0;
    }
    var win = zlinux.WaylandLiveWindow.open("ZUI W3 DataDevice Live Probe", 640, 480) match {
        Option.Some(w) => w,
        Option.None() => { return 1; }
    };
    let dd_probe = win.probe_data_device_capability();
    if !dd_probe.connected
        || !dd_probe.manager_advertised
        || !dd_probe.manager_bound
        || dd_probe.manager_global_version < 1u32
        || dd_probe.protocol_errors != 0u64
    {
        win.close();
        return 2;
    }
    if dd_probe.seat_bound && !dd_probe.data_device_created {
        win.close();
        return 3;
    }
    if !win.roundtrip() || win.protocol_errors_count != 0u64 {
        win.close();
        return 4;
    }
    win.close();
    if win.protocol_errors_count != 0u64 {
        return 5;
    }
    return 0;
}

pub fn test_r22_w3_atspi_live_af_unix_sasl_hello_and_signals() -> i32 {
    // 1. Unique mkdtemp directory for local AF_UNIX listening socket
    let tmp_dir_s = zlinux.dbus_create_temp_dir("/tmp/zui-atspi-r22-") match {
        Option.Some(d) => d,
        Option.None() => { return 1; }
    };
    let tmp_dir = string.as_bytes(tmp_dir_s^);

    // Build "<tmp_dir>/missing.sock" and "<tmp_dir>/bus.sock"
    var missing_addr = string.empty();
    string.append(missing_addr~, "unix:path=", 256) match { .ok(_) => {} .err(_) => {} };
    string.append(missing_addr~, tmp_dir, 256) match { .ok(_) => {} .err(_) => {} };
    string.append(missing_addr~, "/missing.sock", 256) match { .ok(_) => {} .err(_) => {} };

    // 2. Graceful non-blocking fallback when socket path does not exist!
    let miss_tr = zlinux.AtSpiLiveTransport.connect_unix(string.as_bytes(missing_addr^), 50);
    if miss_tr.connected || miss_tr.is_ready() || miss_tr.last_errno == 0 {
        zlinux.dbus_remove_dir(tmp_dir);
        return 2;
    }

    // 3. Real local AF_UNIX listening socket -> connect -> SASL EXTERNAL -> BEGIN -> Hello -> 3 AT-SPI2 signals!
    var sock_path = string.empty();
    string.append(sock_path~, tmp_dir, 256) match { .ok(_) => {} .err(_) => {} };
    string.append(sock_path~, "/bus.sock", 256) match { .ok(_) => {} .err(_) => {} };
    let sp = string.as_bytes(sock_path^);

    var bus_addr = string.empty();
    string.append(bus_addr~, "unix:path=", 256) match { .ok(_) => {} .err(_) => {} };
    string.append(bus_addr~, sp, 256) match { .ok(_) => {} .err(_) => {} };
    string.append(bus_addr~, ",guid=0123456789abcdef0123456789abcdef", 256) match { .ok(_) => {} .err(_) => {} };

    let listen_fd = zlinux.dbus_create_test_unix_listener(false, sp);
    if listen_fd < 0 {
        zlinux.dbus_remove_dir(tmp_dir);
        return 3;
    }

    var client = zlinux.AtSpiLiveTransport.connect_socket(string.as_bytes(bus_addr^), 200);
    if !client.connected || client.is_abstract {
        zlinux.wl_close_fd(listen_fd);
        zlinux.dbus_unlink_path(sp);
        zlinux.dbus_remove_dir(tmp_dir);
        return 4;
    }
    let srv_fd = zlinux.dbus_accept_nonblocking(listen_fd, 200);
    zlinux.wl_close_fd(listen_fd);
    if srv_fd < 0 {
        client.close();
        zlinux.dbus_unlink_path(sp);
        zlinux.dbus_remove_dir(tmp_dir);
        return 5;
    }

    // SASL EXTERNAL auth: client sends `\0AUTH EXTERNAL <hexuid>\r\n`
    if !client.send_sasl_external_auth() {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 6;
    }
    var auth_line: Vec<u8> = Vec.new();
    if !zlinux.dbus_recv_line_crlf(srv_fd, auth_line~, 256, 200) {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 7;
    }
    // Verify leading NUL byte + "AUTH EXTERNAL " prefix
    let al = auth_line.as_slice();
    if al.len() < 18 || al[0] != 0u8 || al[1] != 65u8 || al[2] != 85u8 || al[3] != 84u8 || al[4] != 72u8 {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 8;
    }

    // Server replies OK <guid>\r\n -> client completes recv_sasl_ok_and_begin -> server receives BEGIN\r\n
    if !zlinux.wl_send_wire_packet(srv_fd, "OK 0123456789abcdef0123456789abcdef\r\n") {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 9;
    }
    if !client.recv_sasl_ok_and_begin(200) || !client.authenticated {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 10;
    }
    if !bytes_eq(string.as_bytes(client.server_guid^), "0123456789abcdef0123456789abcdef") {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 11;
    }
    var begin_line: Vec<u8> = Vec.new();
    if !zlinux.dbus_recv_line_crlf(srv_fd, begin_line~, 64, 200) || !bytes_eq(begin_line.as_slice(), "BEGIN\r\n") {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 12;
    }

    // D-Bus org.freedesktop.DBus.Hello handshake
    let hello_ser = client.send_hello();
    if hello_ser == 0u32 {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 13;
    }
    let hello_msg = zlinux.dbus_recv_message(srv_fd, 200) match {
        Option.Some(m) => m,
        Option.None() => {
            client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
            return 14;
        }
    };
    if hello_msg.msg_type != zlinux.dbus_msg_type_method_call()
        || !bytes_eq(string.as_bytes(hello_msg.member^), "Hello")
        || !bytes_eq(string.as_bytes(hello_msg.destination^), "org.freedesktop.DBus")
    {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 15;
    }
    var hrep_body: Vec<u8> = Vec.new();
    zlinux.dbus_append_str(hrep_body~, ":1.77");
    let hrep = zlinux.DbusMessage.method_return(100u32, hello_msg.serial, "s", hrep_body);
    if !zlinux.dbus_send_message(srv_fd, hrep^) {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 16;
    }
    if !client.recv_hello_reply(hello_ser, 200) || !client.is_ready() || !bytes_eq(string.as_bytes(client.unique_name^), ":1.77") {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 17;
    }

    // Emit StateChanged, TextCaretMoved, and FocusChanged signals over the real kernel AF_UNIX socket!
    if !client.emit_state_changed(3u64, "focused", true)
        || !client.emit_text_caret_moved(6u64, 12)
        || !client.emit_focus_changed(6u64, true, "中文搜索框")
    {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 18;
    }
    if client.signals_sent != 3u64 {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 19;
    }

    // Verify signal #1: StateChanged
    let sig1 = zlinux.dbus_recv_message(srv_fd, 200) match {
        Option.Some(m) => m,
        Option.None() => {
            client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
            return 20;
        }
    };
    var s1_det = string.empty();
    var s1_d1: i32 = 0;
    var s1_d2: i32 = 0;
    var s1_val = string.empty();
    let b1 = sig1.body.as_slice();
    let o1a = zlinux.dbus_read_str(b1, 0, b1.len(), s1_det~);
    let o1b = zlinux.dbus_read_i32(b1, o1a, b1.len(), s1_d1~);
    let o1c = zlinux.dbus_read_i32(b1, o1b, b1.len(), s1_d2~);
    let o1d = zlinux.dbus_read_variant_str(b1, o1c, b1.len(), s1_val~);
    if sig1.msg_type != zlinux.dbus_msg_type_signal()
        || !bytes_eq(string.as_bytes(sig1.path^), "/org/a11y/atspi/accessible/3")
        || !bytes_eq(string.as_bytes(sig1.member^), "StateChanged")
        || !bytes_eq(string.as_bytes(sig1.signature^), "siiv")
        || o1d < 0
        || !bytes_eq(string.as_bytes(s1_det^), "focused")
        || s1_d1 != 1
        || !bytes_eq(string.as_bytes(s1_val^), "true")
    {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 21;
    }

    // Verify signal #2: TextCaretMoved
    let sig2 = zlinux.dbus_recv_message(srv_fd, 200) match {
        Option.Some(m) => m,
        Option.None() => {
            client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
            return 22;
        }
    };
    var s2_det = string.empty();
    var s2_caret: i32 = 0;
    let b2 = sig2.body.as_slice();
    let o2a = zlinux.dbus_read_str(b2, 0, b2.len(), s2_det~);
    let o2b = zlinux.dbus_read_i32(b2, o2a, b2.len(), s2_caret~);
    if sig2.msg_type != zlinux.dbus_msg_type_signal()
        || !bytes_eq(string.as_bytes(sig2.path^), "/org/a11y/atspi/accessible/6")
        || !bytes_eq(string.as_bytes(sig2.member^), "TextCaretMoved")
        || o2b < 0
        || s2_caret != 12
    {
        client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
        return 23;
    }

    // Verify signal #3: FocusChanged with UTF-8 CJK node name
    let sig3 = zlinux.dbus_recv_message(srv_fd, 200) match {
        Option.Some(m) => m,
        Option.None() => {
            client.close(); zlinux.wl_close_fd(srv_fd); zlinux.dbus_unlink_path(sp); zlinux.dbus_remove_dir(tmp_dir);
            return 24;
        }
    };
    var s3_det = string.empty();
    var s3_d1: i32 = 0;
    var s3_d2: i32 = 0;
    var s3_name = string.empty();
    let b3 = sig3.body.as_slice();
    let o3a = zlinux.dbus_read_str(b3, 0, b3.len(), s3_det~);
    let o3b = zlinux.dbus_read_i32(b3, o3a, b3.len(), s3_d1~);
    let o3c = zlinux.dbus_read_i32(b3, o3b, b3.len(), s3_d2~);
    let o3d = zlinux.dbus_read_variant_str(b3, o3c, b3.len(), s3_name~);
    client.close();
    zlinux.wl_close_fd(srv_fd);
    zlinux.dbus_unlink_path(sp);
    zlinux.dbus_remove_dir(tmp_dir);
    if sig3.msg_type != zlinux.dbus_msg_type_signal()
        || !bytes_eq(string.as_bytes(sig3.path^), "/org/a11y/atspi/accessible/6")
        || !bytes_eq(string.as_bytes(sig3.member^), "FocusChanged")
        || o3d < 0
        || s3_d1 != 1
        || !bytes_eq(string.as_bytes(s3_name^), "中文搜索框")
    {
        return 25;
    }
    return 0;
}


