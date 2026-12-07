// pixdiff: compares two binary PPM (P6, maxval 255) images of the same size, pixel for pixel.
// A plain file tool (no Wayland, no harness guard needed): it reads two files and prints.
//
//   pixdiff A.ppm B.ppm [--mask X,Y,W,H]... [--region X,Y,W,H] [--threshold T]
//                       [--max N] [--diff OUT.ppm]
//
// --mask excludes a box (live content such as a video; repeatable, up to 64), --region limits
// the comparison to one box (default: the whole image). A pixel's difference is the largest
// absolute difference of its three channels. Prints one line:
//   max=<largest difference> over=<pixels with difference > T> pixels=<compared>
//   mean=<mean difference> bbox=<x,y,w,h of the pixels over T, or -> hist=<0,1,2,3-4,5-8,9-16,17-32,33+>
//   worst=<x,y of the first pixel at max>
// T defaults to 2 (the design's "max channel difference <= 2"). --diff writes an image that is
// black where the pixels are equal and shows the difference, amplified 8x, elsewhere (masked
// boxes dark blue). Exit status: 0, or 1 when --max N is given and max > N; 2 on usage or
// read errors (different sizes included).
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct img {
    int      w, h;
    uint8_t* px;  // RGB
};

static void usage(void) {
    fprintf(stderr, "usage: pixdiff A.ppm B.ppm [--mask X,Y,W,H]... [--region X,Y,W,H] [--threshold T] [--max N] [--diff OUT.ppm]\n");
    exit(2);
}

static int next_token(FILE* f, char* tok, size_t n) {  // PPM header token, skipping comments
    int c;
    size_t i = 0;
    do {
        c = fgetc(f);
        if (c == '#')
            while (c != '\n' && c != EOF)
                c = fgetc(f);
    } while (c == ' ' || c == '\t' || c == '\n' || c == '\r');
    while (c != EOF && c != ' ' && c != '\t' && c != '\n' && c != '\r' && i + 1 < n) {
        tok[i++] = (char)c;
        c        = fgetc(f);
    }
    tok[i] = 0;
    return i ? 0 : -1;  // the single whitespace after the last token is consumed
}

static int read_ppm(const char* path, struct img* im) {
    FILE* f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "pixdiff: cannot open %s: %s\n", path, strerror(errno));
        return -1;
    }
    char t[4][32];
    for (int i = 0; i < 4; i++)
        if (next_token(f, t[i], sizeof t[i])) {
            fprintf(stderr, "pixdiff: %s: bad PPM header\n", path);
            fclose(f);
            return -1;
        }
    im->w = atoi(t[1]), im->h = atoi(t[2]);
    if (strcmp(t[0], "P6") || strcmp(t[3], "255") || im->w <= 0 || im->h <= 0 || im->w > 32768 || im->h > 32768) {
        fprintf(stderr, "pixdiff: %s: only P6 with maxval 255 is supported\n", path);
        fclose(f);
        return -1;
    }
    size_t n = (size_t)im->w * (size_t)im->h * 3;
    im->px   = malloc(n);
    if (!im->px || fread(im->px, 1, n, f) != n) {
        fprintf(stderr, "pixdiff: %s: short read\n", path);
        fclose(f);
        return -1;
    }
    fclose(f);
    return 0;
}

static int parse_box(const char* s, int b[4]) {
    return sscanf(s, "%d,%d,%d,%d", &b[0], &b[1], &b[2], &b[3]) == 4 && b[2] >= 0 && b[3] >= 0 ? 0 : -1;
}

int main(int argc, char** argv) {
    const char* paths[2] = {NULL, NULL};
    int         masks[64][4], nmasks = 0, region[4] = {0, 0, -1, -1};
    int         threshold = 2, maxok = -1;
    const char* diffpath  = NULL;
    int         np        = 0;
    for (int i = 1; i < argc; i++) {
        const char* a = argv[i];
        if (!strcmp(a, "--mask") && i + 1 < argc) {
            if (nmasks >= 64 || parse_box(argv[++i], masks[nmasks]))
                usage();
            nmasks++;
        } else if (!strcmp(a, "--region") && i + 1 < argc) {
            if (parse_box(argv[++i], region))
                usage();
        } else if (!strcmp(a, "--threshold") && i + 1 < argc)
            threshold = atoi(argv[++i]);
        else if (!strcmp(a, "--max") && i + 1 < argc)
            maxok = atoi(argv[++i]);
        else if (!strcmp(a, "--diff") && i + 1 < argc)
            diffpath = argv[++i];
        else if (a[0] != '-' && np < 2)
            paths[np++] = a;
        else
            usage();
    }
    if (np != 2)
        usage();
    struct img A, B;
    if (read_ppm(paths[0], &A) || read_ppm(paths[1], &B))
        return 2;
    if (A.w != B.w || A.h != B.h) {
        fprintf(stderr, "pixdiff: sizes differ: %dx%d vs %dx%d\n", A.w, A.h, B.w, B.h);
        return 2;
    }
    int rx0 = region[0], ry0 = region[1];
    int rx1 = region[2] < 0 ? A.w : region[0] + region[2], ry1 = region[3] < 0 ? A.h : region[1] + region[3];
    if (rx0 < 0)
        rx0 = 0;
    if (ry0 < 0)
        ry0 = 0;
    if (rx1 > A.w)
        rx1 = A.w;
    if (ry1 > A.h)
        ry1 = A.h;

    uint8_t* mask = calloc((size_t)A.w * (size_t)A.h, 1);  // 1 = excluded
    uint8_t* out  = diffpath ? calloc((size_t)A.w * (size_t)A.h * 3, 1) : NULL;
    if (!mask || (diffpath && !out))
        return 2;
    for (int m = 0; m < nmasks; m++)
        for (int y = masks[m][1]; y < masks[m][1] + masks[m][3]; y++)
            for (int x = masks[m][0]; x < masks[m][0] + masks[m][2]; x++)
                if (x >= 0 && y >= 0 && x < A.w && y < A.h)
                    mask[(size_t)y * (size_t)A.w + (size_t)x] = 1;

    long long   pixels = 0, over = 0, hist[8] = {0};
    double      sum = 0;
    int         maxd = 0, wx = -1, wy = -1, bx0 = A.w, by0 = A.h, bx1 = -1, by1 = -1;
    for (int y = ry0; y < ry1; y++) {
        for (int x = rx0; x < rx1; x++) {
            size_t i = (size_t)y * (size_t)A.w + (size_t)x;
            if (mask[i]) {
                if (out)
                    out[i * 3 + 2] = 64;
                continue;
            }
            const uint8_t* a = A.px + i * 3;
            const uint8_t* b = B.px + i * 3;
            int            d = 0;
            for (int c = 0; c < 3; c++) {
                int dc = a[c] > b[c] ? a[c] - b[c] : b[c] - a[c];
                if (dc > d)
                    d = dc;
                if (out) {
                    int v          = dc * 8;
                    out[i * 3 + c] = (uint8_t)(v > 255 ? 255 : v);
                }
            }
            pixels++;
            sum += d;
            hist[d == 0 ? 0 : d == 1 ? 1 : d == 2 ? 2 : d <= 4 ? 3 : d <= 8 ? 4 : d <= 16 ? 5 : d <= 32 ? 6 : 7]++;
            if (d > maxd)
                maxd = d, wx = x, wy = y;
            if (d > threshold) {
                over++;
                if (x < bx0)
                    bx0 = x;
                if (y < by0)
                    by0 = y;
                if (x > bx1)
                    bx1 = x;
                if (y > by1)
                    by1 = y;
            }
        }
    }
    char bbox[64] = "-";
    if (over)
        snprintf(bbox, sizeof bbox, "%d,%d,%d,%d", bx0, by0, bx1 - bx0 + 1, by1 - by0 + 1);
    printf("max=%d over=%lld pixels=%lld mean=%.4f bbox=%s hist=%lld,%lld,%lld,%lld,%lld,%lld,%lld,%lld worst=%d,%d\n", maxd, over, pixels,
           pixels ? sum / (double)pixels : 0.0, bbox, hist[0], hist[1], hist[2], hist[3], hist[4], hist[5], hist[6], hist[7], wx, wy);
    if (out) {
        FILE* f = fopen(diffpath, "wb");
        if (!f || fprintf(f, "P6\n%d %d\n255\n", A.w, A.h) < 0 || fwrite(out, 3, (size_t)A.w * (size_t)A.h, f) != (size_t)A.w * (size_t)A.h) {
            fprintf(stderr, "pixdiff: cannot write %s\n", diffpath);
            if (f)
                fclose(f);
            return 2;
        }
        fclose(f);
    }
    return maxok >= 0 && maxd > maxok ? 1 : 0;
}
