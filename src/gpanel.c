#define _POSIX_C_SOURCE 200809L
#include <cairo/cairo.h>
#include <fcntl.h>
#include <pango/pangocairo.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define BAR_HEIGHT 28
#define NUM_WS 5

struct state {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer_surface;

    uint32_t width;
    uint32_t height;
    bool configured;
    double ptr_x;
    double ptr_y;
    int active_ws;

    unsigned long long prev_total;
    unsigned long long prev_idle;
    int cpu_pct;
    int mem_pct;
    bool net_up;
    long long last_sample_ms;

    double sleep_x;
    double reboot_x;
    double poweroff_x;
};

static int create_shm_file(size_t size) {
    char name[] = "/gpanel-shm-XXXXXX";
    int fd = -1;
    for (int i = 0; i < 10; i++) {
        snprintf(name, sizeof(name), "/gpanel-shm-%d", (int)getpid() + i);
        fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) {
            shm_unlink(name);
            break;
        }
    }
    if (fd >= 0 && ftruncate(fd, (off_t)size) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void read_metrics(struct state *st) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    long long now_ms = (long long)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
    bool do_sample = (st->last_sample_ms == 0 || (now_ms - st->last_sample_ms) >= 900);

    FILE *fp;
    if (do_sample) {
        st->last_sample_ms = now_ms;
        fp = fopen("/proc/stat", "r");
        if (fp) {
            unsigned long long u = 0, n = 0, s = 0, id = 0, io = 0, irq = 0, sirq = 0, steal = 0;
            if (fscanf(fp, "cpu %llu %llu %llu %llu %llu %llu %llu %llu",
                       &u, &n, &s, &id, &io, &irq, &sirq, &steal) >= 4) {
                unsigned long long idle = id + io;
                unsigned long long total = u + n + s + idle + irq + sirq + steal;
                unsigned long long dtotal = total - st->prev_total;
                unsigned long long didle = idle - st->prev_idle;
                if (dtotal > 0 && st->prev_total > 0) {
                    int pct = (int)((100ULL * (dtotal - didle) + dtotal / 2) / dtotal);
                    if (pct < 0) pct = 0;
                    if (pct > 100) pct = 100;
                    st->cpu_pct = pct;
                }
                st->prev_total = total;
                st->prev_idle = idle;
            }
            fclose(fp);
        }

        st->mem_pct = 0;
        fp = fopen("/proc/meminfo", "r");
        if (fp) {
            long mem_total = 0, mem_avail = -1, mem_free = 0, buffers = 0, cached = 0;
            char key[64];
            long val = 0;
            while (fscanf(fp, "%63s %ld kB", key, &val) == 2) {
                if (strcmp(key, "MemTotal:") == 0) mem_total = val;
                else if (strcmp(key, "MemAvailable:") == 0) mem_avail = val;
                else if (strcmp(key, "MemFree:") == 0) mem_free = val;
                else if (strcmp(key, "Buffers:") == 0) buffers = val;
                else if (strcmp(key, "Cached:") == 0) cached = val;
                int ch;
                while ((ch = fgetc(fp)) != '\n' && ch != EOF) {}
            }
            if (mem_avail < 0) mem_avail = mem_free + buffers + cached;
            if (mem_total > 0) {
                int pct = (int)((100L * (mem_total - mem_avail) + mem_total / 2) / mem_total);
                if (pct < 0) pct = 0;
                if (pct > 100) pct = 100;
                st->mem_pct = pct;
            }
            fclose(fp);
        }

        st->net_up = false;
        fp = fopen("/sys/class/net/eth0/operstate", "r");
        if (fp) {
            char buf[32] = {0};
            if (fgets(buf, sizeof(buf), fp)) {
                if (strncmp(buf, "up", 2) == 0) st->net_up = true;
            }
            fclose(fp);
        }
    }

    /* Query Hyprland or Sway active workspace */
    if (getenv("HYPRLAND_INSTANCE_SIGNATURE")) {
        fp = popen("hyprctl activeworkspace -j 2>/dev/null", "r");
        if (fp) {
            char json[2048];
            size_t len = fread(json, 1, sizeof(json) - 1, fp);
            json[len] = '\0';
            pclose(fp);
            char *idpos = strstr(json, "\"id\":");
            int num = 0;
            if (idpos && sscanf(idpos + 5, "%d", &num) == 1 && num >= 1 && num <= NUM_WS) {
                st->active_ws = num;
            }
        }
    } else {
        fp = popen("swaymsg -t get_workspaces -r 2>/dev/null", "r");
        if (fp) {
            char json[4096];
            size_t len = fread(json, 1, sizeof(json) - 1, fp);
            json[len] = '\0';
            pclose(fp);
            char *fpos = strstr(json, "\"focused\": true");
            if (fpos) {
                /* Walk backwards to nearest "num": N */
                for (char *p = fpos; p > json; p--) {
                    int num = 0;
                    if (strncmp(p, "\"num\":", 6) == 0 && sscanf(p + 6, "%d", &num) == 1) {
                        if (num >= 1 && num <= NUM_WS) st->active_ws = num;
                        break;
                    }
                }
            }
        }
    }
}

static void draw_text(cairo_t *cr, PangoLayout *layout, const char *txt,
                      double x, double y, double r, double g, double b) {
    pango_layout_set_text(layout, txt, -1);
    cairo_set_source_rgb(cr, r, g, b);
    cairo_move_to(cr, x, y);
    pango_cairo_show_layout(cr, layout);
}

static void buffer_release(void *data, struct wl_buffer *buf) {
    (void)data;
    wl_buffer_destroy(buf);
}
static const struct wl_buffer_listener buf_listener = { .release = buffer_release };

static void draw_pill(cairo_t *cr, PangoLayout *layout, double x, double w, double h,
                      const char *label, bool active) {
    if (active) {
        cairo_set_source_rgb(cr, 0.96, 0.96, 0.96);
        cairo_rectangle(cr, x, 4, w, h - 9);
        cairo_fill(cr);
    } else {
        cairo_set_source_rgb(cr, 0.086, 0.086, 0.086);
        cairo_rectangle(cr, x, 4, w, h - 9);
        cairo_fill(cr);
        cairo_set_source_rgb(cr, 0.25, 0.25, 0.25);
        cairo_set_line_width(cr, 1.0);
        cairo_rectangle(cr, x + 0.5, 4.5, w - 1, h - 10);
        cairo_stroke(cr);
    }
    int tw = 0, th = 0;
    pango_layout_set_text(layout, label, -1);
    pango_layout_get_pixel_size(layout, &tw, &th);
    double tx = x + (w - tw) / 2.0;
    double ty = (h - th) / 2.0 - 0.5;
    draw_text(cr, layout, label, tx, ty,
              active ? 0.05 : 0.92, active ? 0.05 : 0.92, active ? 0.05 : 0.92);
}

static void render_frame(struct state *st) {
    if (!st->configured || st->width == 0) return;

    uint32_t w = st->width;
    uint32_t h = st->height;
    uint32_t stride = w * 4;
    size_t size = (size_t)stride * h;

    int fd = create_shm_file(size);
    if (fd < 0) return;
    void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) {
        close(fd);
        return;
    }

    struct wl_shm_pool *pool = wl_shm_create_pool(st->shm, fd, (int32_t)size);
    struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, (int32_t)w, (int32_t)h, (int32_t)stride, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);

    cairo_surface_t *cs = cairo_image_surface_create_for_data((unsigned char *)data, CAIRO_FORMAT_ARGB32, (int)w, (int)h, (int)stride);
    cairo_t *cr = cairo_create(cs);

    /* Obsidian background #0D0D0D */
    cairo_set_source_rgb(cr, 0.051, 0.051, 0.051);
    cairo_paint(cr);

    /* 1px bottom border #262626 */
    cairo_set_source_rgb(cr, 0.149, 0.149, 0.149);
    cairo_rectangle(cr, 0, h - 1, w, 1);
    cairo_fill(cr);

    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *desc = pango_font_description_from_string("DejaVu Sans Mono 9.5");
    pango_layout_set_font_description(layout, desc);
    pango_font_description_free(desc);

    /* Left: [ APPS ] [ Files ] [ Editor ] [ Terminal ] */
    draw_pill(cr, layout, 8, 52, h, "APPS", false);
    draw_pill(cr, layout, 66, 60, h, "Files", false);
    draw_pill(cr, layout, 132, 66, h, "Editor", false);
    draw_pill(cr, layout, 204, 80, h, "Terminal", false);

    /* Workspace pills 1..5 at x = 294..420 (22px each + 4px gap) */
    for (int i = 1; i <= NUM_WS; i++) {
        double wx = 294.0 + (i - 1) * 26.0;
        char ws_label[4];
        snprintf(ws_label, sizeof(ws_label), "%d", i);
        draw_pill(cr, layout, wx, 22, h, ws_label, (i == st->active_ws));
    }

    /* Center: HH:MM · YYYY-MM-DD */
    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    char clock_buf[64];
    strftime(clock_buf, sizeof(clock_buf), "%H:%M \xC2\xB7 %Y-%m-%d", &tm_now);
    pango_layout_set_text(layout, clock_buf, -1);
    int tw = 0, th = 0;
    pango_layout_get_pixel_size(layout, &tw, &th);
    draw_text(cr, layout, clock_buf, ((double)w - tw) / 2.0, 6, 0.96, 0.96, 0.96);

    /* Right: CPU | MEM | NET  [ Sleep ] [ Reboot ] [ Poweroff ] */
    read_metrics(st);
    st->poweroff_x = (double)w - 8.0 - 70.0;
    st->reboot_x   = st->poweroff_x - 6.0 - 58.0;
    st->sleep_x    = st->reboot_x - 6.0 - 52.0;

    draw_pill(cr, layout, st->sleep_x, 52, h, "Sleep", false);
    draw_pill(cr, layout, st->reboot_x, 58, h, "Reboot", false);
    draw_pill(cr, layout, st->poweroff_x, 70, h, "Poweroff", false);

    char right_buf[128];
    snprintf(right_buf, sizeof(right_buf), "CPU %2d%% | MEM %2d%% | NET %s",
             st->cpu_pct, st->mem_pct, st->net_up ? "up" : "dn");
    pango_layout_set_text(layout, right_buf, -1);
    pango_layout_get_pixel_size(layout, &tw, &th);
    draw_text(cr, layout, right_buf, st->sleep_x - tw - 12.0, 6, 0.85, 0.85, 0.85);

    g_object_unref(layout);
    cairo_destroy(cr);
    cairo_surface_destroy(cs);
    munmap(data, size);

    wl_buffer_add_listener(buffer, &buf_listener, NULL);
    wl_surface_attach(st->surface, buffer, 0, 0);
    wl_surface_damage_buffer(st->surface, 0, 0, (int32_t)w, (int32_t)h);
    wl_surface_commit(st->surface);
}

static void spawn_cmd(const char *cmd) {
    if (fork() == 0) {
        setsid();
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
}

static void ptr_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t x, wl_fixed_t y) {
    (void)p; (void)s; (void)sf;
    struct state *st = d;
    st->ptr_x = wl_fixed_to_double(x);
    st->ptr_y = wl_fixed_to_double(y);
}
static void ptr_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) { (void)d; (void)p; (void)s; (void)sf; }
static void ptr_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
    (void)p; (void)t;
    struct state *st = d;
    st->ptr_x = wl_fixed_to_double(x);
    st->ptr_y = wl_fixed_to_double(y);
}
static void ptr_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t btn, uint32_t state) {
    (void)p; (void)s; (void)t;
    struct state *st = d;
    if (state != WL_POINTER_BUTTON_STATE_PRESSED || btn != 0x110) return;

    if (st->ptr_x >= 8 && st->ptr_x <= 60) {
        spawn_cmd("bemenu-run -i -p 'APPS' --fn 'DejaVu Sans Mono 10' --tb '#0D0D0D' --tf '#F5F5F5' --fb '#0D0D0D' --ff '#F5F5F5' --nb '#0D0D0D' --nf '#A0A0A0' --hb '#1E1E1E' --hf '#FFFFFF' --sb '#1E1E1E' --sf '#FFFFFF' --bdr '#333333' --border 1");
    } else if (st->ptr_x >= 66 && st->ptr_x <= 126) {
        spawn_cmd("pcmanfm");
    } else if (st->ptr_x >= 132 && st->ptr_x <= 198) {
        spawn_cmd("foot -e nvim");
    } else if (st->ptr_x >= 204 && st->ptr_x <= 284) {
        spawn_cmd("ghostty");
    } else if (st->ptr_x >= 294 && st->ptr_x <= 422) {
        int ws = 1 + (int)((st->ptr_x - 294.0) / 26.0);
        if (ws >= 1 && ws <= NUM_WS) {
            char cmd[96];
            if (getenv("HYPRLAND_INSTANCE_SIGNATURE")) {
                snprintf(cmd, sizeof(cmd), "hyprctl dispatch workspace %d >/dev/null 2>&1", ws);
            } else {
                snprintf(cmd, sizeof(cmd), "swaymsg workspace number %d >/dev/null 2>&1", ws);
            }
            spawn_cmd(cmd);
            st->active_ws = ws;
            render_frame(st);
        }
    } else if (st->sleep_x > 0 && st->ptr_x >= st->sleep_x && st->ptr_x <= st->sleep_x + 52) {
        spawn_cmd("sudo /usr/bin/malik-sleep");
    } else if (st->reboot_x > 0 && st->ptr_x >= st->reboot_x && st->ptr_x <= st->reboot_x + 58) {
        spawn_cmd("sudo reboot");
    } else if (st->poweroff_x > 0 && st->ptr_x >= st->poweroff_x && st->ptr_x <= st->poweroff_x + 70) {
        spawn_cmd("sudo poweroff");
    }
}
static void ptr_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) { (void)d; (void)p; (void)t; (void)a; (void)v; }
static void ptr_frame(void *d, struct wl_pointer *p) { (void)d; (void)p; }
static void ptr_axis_source(void *d, struct wl_pointer *p, uint32_t s) { (void)d; (void)p; (void)s; }
static void ptr_axis_stop(void *d, struct wl_pointer *p, uint32_t t, uint32_t a) { (void)d; (void)p; (void)t; (void)a; }
static void ptr_axis_discrete(void *d, struct wl_pointer *p, uint32_t a, int32_t v) { (void)d; (void)p; (void)a; (void)v; }

static const struct wl_pointer_listener ptr_listener = {
    .enter = ptr_enter, .leave = ptr_leave, .motion = ptr_motion,
    .button = ptr_button, .axis = ptr_axis, .frame = ptr_frame,
    .axis_source = ptr_axis_source, .axis_stop = ptr_axis_stop, .axis_discrete = ptr_axis_discrete,
};

static void seat_caps(void *d, struct wl_seat *seat, uint32_t caps) {
    struct state *st = d;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !st->pointer) {
        st->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(st->pointer, &ptr_listener, st);
    }
}
static void seat_name(void *d, struct wl_seat *seat, const char *name) { (void)d; (void)seat; (void)name; }
static const struct wl_seat_listener seat_listener = { .capabilities = seat_caps, .name = seat_name };

static void layer_configure(void *d, struct zwlr_layer_surface_v1 *ls, uint32_t serial, uint32_t w, uint32_t h) {
    struct state *st = d;
    zwlr_layer_surface_v1_ack_configure(ls, serial);
    st->width = w > 0 ? w : 1024;
    st->height = h > 0 ? h : BAR_HEIGHT;
    st->configured = true;
    render_frame(st);
}
static void layer_closed(void *d, struct zwlr_layer_surface_v1 *ls) { (void)d; (void)ls; exit(0); }
static const struct zwlr_layer_surface_v1_listener layer_listener = { .configure = layer_configure, .closed = layer_closed };

static void reg_global(void *d, struct wl_registry *reg, uint32_t id, const char *iface, uint32_t ver) {
    (void)ver;
    struct state *st = d;
    if (strcmp(iface, wl_compositor_interface.name) == 0) {
        st->compositor = wl_registry_bind(reg, id, &wl_compositor_interface, 4);
    } else if (strcmp(iface, wl_shm_interface.name) == 0) {
        st->shm = wl_registry_bind(reg, id, &wl_shm_interface, 1);
    } else if (strcmp(iface, wl_seat_interface.name) == 0) {
        st->seat = wl_registry_bind(reg, id, &wl_seat_interface, 5);
        wl_seat_add_listener(st->seat, &seat_listener, st);
    } else if (strcmp(iface, zwlr_layer_shell_v1_interface.name) == 0) {
        st->layer_shell = wl_registry_bind(reg, id, &zwlr_layer_shell_v1_interface, 1);
    }
}
static void reg_remove(void *d, struct wl_registry *reg, uint32_t id) { (void)d; (void)reg; (void)id; }
static const struct wl_registry_listener reg_listener = { .global = reg_global, .global_remove = reg_remove };

int main(void) {
    struct state st = { .height = BAR_HEIGHT, .active_ws = 1 };
    st.display = wl_display_connect(NULL);
    if (!st.display) {
        fprintf(stderr, "gpanel: failed to connect to Wayland display\n");
        return 1;
    }

    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &reg_listener, &st);
    wl_display_roundtrip(st.display);
    if (!st.compositor || !st.shm || !st.layer_shell) {
        fprintf(stderr, "gpanel: missing Wayland globals (comp=%p shm=%p layer=%p)\n",
                (void *)st.compositor, (void *)st.shm, (void *)st.layer_shell);
        return 1;
    }

    st.surface = wl_compositor_create_surface(st.compositor);
    st.layer_surface = zwlr_layer_shell_v1_get_layer_surface(
        st.layer_shell, st.surface, NULL, ZWLR_LAYER_SHELL_V1_LAYER_TOP, "gpanel");
    zwlr_layer_surface_v1_set_size(st.layer_surface, 0, BAR_HEIGHT);
    zwlr_layer_surface_v1_set_anchor(st.layer_surface,
        ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(st.layer_surface, BAR_HEIGHT);
    zwlr_layer_surface_v1_add_listener(st.layer_surface, &layer_listener, &st);
    wl_surface_commit(st.surface);

    struct pollfd pfd = { .fd = wl_display_get_fd(st.display), .events = POLLIN };
    while (wl_display_dispatch_pending(st.display) >= 0) {
        wl_display_flush(st.display);
        int ret = poll(&pfd, 1, 1000);
        if (ret > 0 && (pfd.revents & POLLIN)) {
            if (wl_display_dispatch(st.display) < 0) break;
        }
        render_frame(&st);
    }
    return 0;
}
