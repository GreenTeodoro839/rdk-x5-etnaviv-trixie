/*============================================================================
BSD 3-Clause License

Copyright (c) 2026, RDK X5 etnaviv contributors
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
============================================================================*/

/* Minimal GTK3/GLib ABI declarations so no libgtk-3-dev headers are needed. */
typedef struct _GtkWidget GtkWidget;
typedef struct _GtkBuilder GtkBuilder;
typedef int gboolean;

extern GtkBuilder *gtk_builder_new_from_file(const char *filename);
extern void *gtk_builder_get_object(GtkBuilder *builder, const char *name);
extern void gtk_label_set_text(GtkWidget *label, const char *str);
extern void gtk_container_remove(GtkWidget *container, GtkWidget *widget);
extern void g_object_unref(void *object);
extern const char *g_dpgettext2(const char *domain, const char *context,
                                const char *msgid);

#include <ctype.h>
#include <regex.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define RPCC_ABOUT_UI "/usr/share/rpcc/ui/about.ui"
#define RDK_MANIFEST "/etc/rdk-x5-build-manifest.txt"

static GtkBuilder *builder;

static char *trim(char *s)
{
    char *end;
    while (*s && isspace((unsigned char)*s)) s++;
    end = s + strlen(s);
    while (end > s && isspace((unsigned char)end[-1])) end--;
    *end = '\0';
    return s;
}

static int read_trim_file(const char *path, char *out, size_t out_sz)
{
    FILE *fp;
    size_t n;
    char *s;

    if (!out_sz) return 0;
    out[0] = '\0';
    fp = fopen(path, "rb");
    if (!fp) return 0;
    n = fread(out, 1, out_sz - 1, fp);
    fclose(fp);
    out[n] = '\0';
    s = trim(out);
    if (s != out) memmove(out, s, strlen(s) + 1);
    return out[0] != '\0';
}

static int manifest_value(const char *key, char *out, size_t out_sz)
{
    FILE *fp;
    char *line = NULL;
    size_t cap = 0, key_len = strlen(key);
    int found = 0;

    fp = fopen(RDK_MANIFEST, "r");
    if (!fp) return 0;
    while (getline(&line, &cap, fp) != -1) {
        if (!strncmp(line, key, key_len) && line[key_len] == '=') {
            char *v = trim(line + key_len + 1);
            snprintf(out, out_sz, "%s", v);
            found = out[0] != '\0';
            break;
        }
    }
    free(line);
    fclose(fp);
    return found;
}

static void set_label(const char *id, const char *text)
{
    GtkWidget *w;

    if (!builder || !text) return;
    w = (GtkWidget *)gtk_builder_get_object(builder, id);
    if (w) gtk_label_set_text(w, text);
}

static void fill_platform(void)
{
    char buf[256];
    if (read_trim_file("/sys/firmware/devicetree/base/model", buf, sizeof(buf)) ||
        read_trim_file("/sys/class/dmi/id/product_name", buf, sizeof(buf)))
        set_label("lbl_platform", buf);
}

static void fill_memory(void)
{
    char size[64], type[64], freq[64], memstr[64], text[256];
    unsigned long mb;

    type[0] = freq[0] = '\0';
    if (read_trim_file("/sys/class/socinfo/ddr_size", size, sizeof(size))) {
        char *end = NULL;
        mb = strtoul(size, &end, 10);
        if (end != size && mb > 0) {
            while (*end == ' ') end++;
            if (!strncmp(end, "MB", 2)) {
                read_trim_file("/sys/class/socinfo/ddr_type", type, sizeof(type));
                read_trim_file("/sys/class/socinfo/ddr_freq", freq, sizeof(freq));
                if (mb % 1024 == 0)
                    snprintf(memstr, sizeof(memstr), "%lu GB", mb / 1024);
                else
                    snprintf(memstr, sizeof(memstr), "%lu MB", mb);
                if (type[0] && freq[0])
                    snprintf(text, sizeof(text), "%s (%s, %s)", memstr, type, freq);
                else if (type[0])
                    snprintf(text, sizeof(text), "%s (%s)", memstr, type);
                else if (freq[0])
                    snprintf(text, sizeof(text), "%s (%s)", memstr, freq);
                else
                    snprintf(text, sizeof(text), "%s", memstr);
                set_label("lbl_memory", text);
                return;
            }
        }
    }

    FILE *fp = fopen("/proc/meminfo", "r");
    if (!fp) return;
    char *line = NULL;
    size_t cap = 0;
    while (getline(&line, &cap, fp) != -1) {
        unsigned long long kb = 0;
        if (sscanf(line, "MemTotal: %llu", &kb) == 1 && kb > 0) {
            unsigned long mib = (unsigned long)(kb / 1024ULL);
            if (mib && mib % 1024 == 0)
                snprintf(text, sizeof(text), "%lu GB", mib / 1024);
            else
                snprintf(text, sizeof(text), "%lu MB", mib);
            set_label("lbl_memory", text);
            break;
        }
    }
    free(line);
    fclose(fp);
}

static int is_all_zeros(const char *s)
{
    if (!*s) return 1;
    for (; *s; s++) {
        if (*s != '0') return 0;
    }
    return 1;
}

static void fill_serial(void)
{
    char soc[64], board[64], uid[128], base[192], mid[64], out[384];

    soc[0] = board[0] = uid[0] = base[0] = mid[0] = '\0';
    read_trim_file("/sys/class/socinfo/soc_name", soc, sizeof(soc));
    read_trim_file("/sys/class/socinfo/board_id", board, sizeof(board));
    read_trim_file("/sys/class/socinfo/soc_uid", uid, sizeof(uid));

    if (soc[0] && board[0])
        snprintf(base, sizeof(base), "%s \xc2\xb7 Board %s", soc, board);
    else if (soc[0])
        snprintf(base, sizeof(base), "%s", soc);
    else if (board[0])
        snprintf(base, sizeof(base), "Board %s", board);

    if (uid[0] && !is_all_zeros(uid)) {
        if (base[0])
            snprintf(out, sizeof(out), "%s \xc2\xb7 %s", base, uid);
        else
            snprintf(out, sizeof(out), "%s", uid);
        set_label("lbl_serial", out);
        return;
    }

    if (read_trim_file("/etc/machine-id", mid, sizeof(mid)) && strlen(mid) >= 12) {
        int i, hex_ok = 1;
        for (i = 0; i < 12; i++) {
            if (!isxdigit((unsigned char)mid[i])) { hex_ok = 0; break; }
        }
        if (hex_ok) {
            if (base[0])
                snprintf(out, sizeof(out), "%s (id:%.12s)", base, mid);
            else
                snprintf(out, sizeof(out), "id:%.12s", mid);
            set_label("lbl_serial", out);
            return;
        }
    }

    if (base[0]) {
        set_label("lbl_serial", base);
        return;
    }

    FILE *fp = fopen("/proc/cpuinfo", "r");
    if (!fp) return;
    char *line = NULL;
    size_t cap = 0;
    while (getline(&line, &cap, fp) != -1) {
        if (!strncmp(line, "Serial", 6)) {
            char *colon = strchr(line, ':');
            if (colon) {
                char *v = trim(colon + 1);
                if (*v) set_label("lbl_serial", v);
            }
            break;
        }
    }
    free(line);
    fclose(fp);
}

static void fill_debian(void)
{
    FILE *fp = fopen("/etc/os-release", "r");
    if (!fp) return;
    char *line = NULL;
    size_t cap = 0;
    while (getline(&line, &cap, fp) != -1) {
        if (!strncmp(line, "PRETTY_NAME=", 12)) {
            char *v = trim(line + 12);
            size_t len = strlen(v);
            if (len >= 2 && ((v[0] == '"' && v[len - 1] == '"') ||
                             (v[0] == '\'' && v[len - 1] == '\''))) {
                v[len - 1] = '\0';
                v++;
            }
            if (*v) set_label("lbl_debian", v);
            break;
        }
    }
    free(line);
    fclose(fp);
}

static void fill_image(void)
{
    char ts[64], date[16] = "", branch[64] = "", commit_full[128] = "", commit[32] = "";
    char out[256];

    if (!manifest_value("image_packed_utc", ts, sizeof(ts))) {
        FILE *fp = fopen("/etc/rpi-issue", "r");
        if (fp) {
            char *line = NULL;
            size_t cap = 0;
            if (getline(&line, &cap, fp) != -1) {
                char *v = trim(line);
                if (*v) set_label("lbl_image", v);
            }
            free(line);
            fclose(fp);
        }
        return;
    }

    if (strlen(ts) >= 10 && ts[4] == '-' && ts[7] == '-') {
        memcpy(date, ts, 10);
        date[10] = '\0';
    }
    manifest_value("kernel_branch", branch, sizeof(branch));
    if (manifest_value("image_toolkit_commit", commit_full, sizeof(commit_full)) &&
        strlen(commit_full) >= 7) {
        if (strstr(commit_full, "-dirty"))
            snprintf(commit, sizeof(commit), "%.7s-dirty", commit_full);
        else
            snprintf(commit, sizeof(commit), "%.7s", commit_full);
    }

    if (date[0] && branch[0] && commit[0])
        snprintf(out, sizeof(out), "%s (%s @ %s)", date, branch, commit);
    else if (date[0] && branch[0])
        snprintf(out, sizeof(out), "%s (%s)", date, branch);
    else if (date[0] && commit[0])
        snprintf(out, sizeof(out), "%s (@ %s)", date, commit);
    else
        snprintf(out, sizeof(out), "%s", date[0] ? date : ts);
    set_label("lbl_image", out);
}

static void fill_initial_update_fallback(void)
{
    char ts[64], buf[64];

    if (manifest_value("image_packed_utc", ts, sizeof(ts)) && strlen(ts) >= 16 &&
        (ts[10] == 'T' || ts[10] == ' ') && ts[13] == ':') {
        snprintf(buf, sizeof(buf), "%.10s %.5s UTC", ts, ts + 11);
        set_label("lbl_update", buf);
        set_label("lbl_updateby", "Initial image (build-image)");
    }
}

static void fill_last_update(void)
{
    static const char pattern[] =
        "^Commandline: (apt(-get)?( [^ ]+)* (full-|dist-)?upgrade( |$)"
        "|packagekit role='update-packages')";
    regex_t re;
    int i, found = 0;

    if (regcomp(&re, pattern, REG_EXTENDED | REG_NOSUB) != 0) {
        fill_initial_update_fallback();
        return;
    }

    for (i = 0; i < 32 && !found; i++) {
        char path[128], cmdline[160], last_end[128] = "", last_cmd[256] = "";
        FILE *fp = NULL;
        int is_pipe = 0;

        if (i == 0) {
            snprintf(path, sizeof(path), "/var/log/apt/history.log");
            fp = fopen(path, "r");
        } else {
            snprintf(path, sizeof(path), "/var/log/apt/history.log.%d.gz", i);
            if (access(path, R_OK) == 0) {
                snprintf(cmdline, sizeof(cmdline), "gzip -dc %s 2>/dev/null", path);
                fp = popen(cmdline, "r");
                is_pipe = 1;
            } else {
                snprintf(path, sizeof(path), "/var/log/apt/history.log.%d", i);
                if (access(path, R_OK) == 0) fp = fopen(path, "r");
            }
        }
        if (!fp) break;

        char *line = NULL, *cur_cmd = NULL;
        size_t cap = 0;
        int valid = 0;
        while (getline(&line, &cap, fp) != -1) {
            size_t l = strlen(line);
            while (l > 0 && (line[l - 1] == '\n' || line[l - 1] == '\r'))
                line[--l] = '\0';
            if (!strncmp(line, "Start-Date:", 11)) {
                free(cur_cmd);
                cur_cmd = NULL;
                valid = 1;
            } else if (!strncmp(line, "Error:", 6)) {
                valid = 0;
            } else if (!strncmp(line, "Commandline:", 12) &&
                       regexec(&re, line, 0, NULL, 0) == 0) {
                free(cur_cmd);
                cur_cmd = strdup(trim(line + 12));
            } else if (!strncmp(line, "End-Date:", 9) && cur_cmd && valid) {
                snprintf(last_end, sizeof(last_end), "%s", trim(line + 9));
                snprintf(last_cmd, sizeof(last_cmd), "%s", cur_cmd);
            }
        }
        free(line);
        free(cur_cmd);
        if (is_pipe) pclose(fp); else fclose(fp);

        if (last_end[0] && last_cmd[0]) {
            set_label("lbl_update", last_end);
            set_label("lbl_updateby", last_cmd);
            found = 1;
        }
    }

    regfree(&re);
    if (!found) fill_initial_update_fallback();
}

void init_plugin(GtkWidget *parent)
{
    char buf[256];

    (void)parent;
    builder = gtk_builder_new_from_file(RPCC_ABOUT_UI);
    if (!builder) return;

    fill_platform();
    fill_memory();
    fill_serial();
    fill_debian();
    if (read_trim_file("/proc/sys/kernel/osrelease", buf, sizeof(buf)))
        set_label("lbl_kernel", buf);
#if defined(__aarch64__)
    set_label("lbl_arch", "arm64");
#elif defined(__arm__)
    set_label("lbl_arch", "armhf");
#elif defined(__x86_64__)
    set_label("lbl_arch", "amd64");
#else
    set_label("lbl_arch", "unknown");
#endif
    fill_image();
    fill_last_update();
}

int plugin_tabs(void)
{
    return 1;
}

const char *tab_name(int tab)
{
    (void)tab;
    return g_dpgettext2(NULL, "tab", "About");
}

const char *icon_name(int tab)
{
    (void)tab;
    return "dialog-question";
}

const char *tab_id(int tab)
{
    (void)tab;
    return NULL;
}

GtkWidget *get_tab(int tab)
{
    GtkWidget *window, *plugin;

    (void)tab;
    if (!builder) return NULL;
    window = (GtkWidget *)gtk_builder_get_object(builder, "main_window");
    plugin = (GtkWidget *)gtk_builder_get_object(builder, "plugin");
    if (window && plugin) gtk_container_remove(window, plugin);
    return plugin;
}

gboolean reboot_needed(void)
{
    return 0;
}

void free_plugin(void)
{
    if (builder) {
        g_object_unref(builder);
        builder = NULL;
    }
}
