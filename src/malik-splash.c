#include <fcntl.h>
#include <linux/fb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static void fill_rect(uint8_t *fb, const struct fb_fix_screeninfo *finfo,
                      const struct fb_var_screeninfo *vinfo,
                      int x, int y, int w, int h, uint32_t rgb) {
    if (vinfo->bits_per_pixel != 32) return;
    int x2 = x + w, y2 = y + h;
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x2 > (int)vinfo->xres) x2 = (int)vinfo->xres;
    if (y2 > (int)vinfo->yres) y2 = (int)vinfo->yres;
    for (int py = y; py < y2; py++) {
        uint32_t *row = (uint32_t *)(fb + (size_t)py * finfo->line_length);
        for (int px = x; px < x2; px++) {
            row[px] = rgb;
        }
    }
}

int main(int argc, char **argv) {
    int pct = (argc > 1) ? atoi(argv[1]) : 50;
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;

    int fd = open("/dev/fb0", O_RDWR);
    if (fd < 0) return 0;

    struct fb_fix_screeninfo finfo;
    struct fb_var_screeninfo vinfo;
    if (ioctl(fd, FBIOGET_FSCREENINFO, &finfo) < 0 ||
        ioctl(fd, FBIOGET_VSCREENINFO, &vinfo) < 0) {
        close(fd);
        return 0;
    }

    size_t screensize = (size_t)finfo.line_length * vinfo.yres;
    uint8_t *fb = mmap(NULL, screensize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (fb == MAP_FAILED) {
        close(fd);
        return 0;
    }

    int W = (int)vinfo.xres;
    int H = (int)vinfo.yres;
    int cx = W / 2;
    int cy = H / 2;

    /* Obsidian background #0D0D0D */
    fill_rect(fb, &finfo, &vinfo, 0, 0, W, H, 0x000D0D0D);

    /* Minimal Swiss-Grid centered emblem */
    int box_w = 160, box_h = 44;
    int bx = cx - box_w / 2, by = cy - 48;
    fill_rect(fb, &finfo, &vinfo, bx, by, box_w, box_h, 0x00262626);
    fill_rect(fb, &finfo, &vinfo, bx + 1, by + 1, box_w - 2, box_h - 2, 0x00141414);
    /* Crisp monochrome M-glyph */
    fill_rect(fb, &finfo, &vinfo, bx + 20, by + 12, 4, 20, 0x00F5F5F5);
    fill_rect(fb, &finfo, &vinfo, bx + 24, by + 16, 4, 4, 0x00F5F5F5);
    fill_rect(fb, &finfo, &vinfo, bx + 28, by + 20, 4, 4, 0x00F5F5F5);
    fill_rect(fb, &finfo, &vinfo, bx + 32, by + 16, 4, 4, 0x00F5F5F5);
    fill_rect(fb, &finfo, &vinfo, bx + 36, by + 12, 4, 20, 0x00F5F5F5);
    /* Accent bars */
    fill_rect(fb, &finfo, &vinfo, bx + 54, by + 15, 86, 4, 0x00F5F5F5);
    fill_rect(fb, &finfo, &vinfo, bx + 54, by + 25, 58, 3, 0x00666666);

    /* Progress bar track + fill */
    int bar_w = 240, bar_h = 6;
    int bar_x = cx - bar_w / 2, bar_y = cy + 16;
    fill_rect(fb, &finfo, &vinfo, bar_x, bar_y, bar_w, bar_h, 0x00262626);
    int fill_w = (bar_w - 2) * pct / 100;
    if (fill_w > 0) {
        fill_rect(fb, &finfo, &vinfo, bar_x + 1, bar_y + 1, fill_w, bar_h - 2, 0x00F5F5F5);
    }

    munmap(fb, screensize);
    close(fd);
    return 0;
}
