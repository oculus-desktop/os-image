/* SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 *
 * auth (greetd only): before systemd-homed takes hold of the home, hands the password to oculus-home-migrate and
 * passes its progress to the login screen as info messages "oculus-home-migrate:LINE". A question ("ask WHAT") is a
 * visible prompt "oculus-home-migrate?:WHAT", whose answer goes back to the service.
 * account (every login): refuses a user whose home is only partly moved. */
#define _GNU_SOURCE
#include <security/pam_ext.h>
#include <security/pam_modules.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <syslog.h>
#include <unistd.h>

#define SOCKET_PATH "/run/oculus-home-migrate.sock"
#define STATE_DIR "/var/lib/oculus/home-migrate"

static int valid_name (const char *user) {
    size_t length = strlen (user);
    return length > 0 && length <= 31 && user[0] >= 'a' && user[0] <= 'z'
        && strspn (user, "abcdefghijklmnopqrstuvwxyz0123456789-_") == length;
}

/* 1 while files are split between the old and new home */
static int half_moved (const char *user) {
    char path[256], content[64] = "";
    snprintf (path, sizeof path, STATE_DIR "/%s.json", user);
    FILE *file = fopen (path, "re");
    if (!file) {
        /* A record that is there but cannot be read (an SELinux denial, say) must not let anyone in */
        return errno != ENOENT;
    }
    size_t read_bytes = fread (content, 1, sizeof content - 1, file);
    content[read_bytes] = '\0';
    fclose (file);
    return strstr (content, "verify") == NULL;
}

int pam_sm_authenticate (pam_handle_t *pamh, int flags, int argc, const char **argv) {
    const char *user = NULL, *password = NULL;
    if (pam_get_user (pamh, &user, NULL) != PAM_SUCCESS || !user || !valid_name (user)) {
        return PAM_IGNORE;
    }
    /* The service decides whether there is anything to do: the login screen's PAM stack (xdm_t) may not look at
     * systemd-homed's records */
    if (pam_get_authtok (pamh, PAM_AUTHTOK, &password, NULL) != PAM_SUCCESS || !password
        || strchr (password, '\n')) {
        return PAM_IGNORE;
    }

    struct sockaddr_un address = { .sun_family = AF_UNIX, .sun_path = SOCKET_PATH };
    int fd = socket (AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0 || connect (fd, (struct sockaddr *) &address, sizeof address) != 0) {
        pam_syslog (pamh, LOG_WARNING, "cannot reach oculus-home-migrate: %m");
        if (fd >= 0) {
            close (fd);
        }
        return half_moved (user) ? PAM_AUTH_ERR : PAM_IGNORE;
    }
    if (send (fd, user, strlen (user), MSG_NOSIGNAL) < 0 || send (fd, "\n", 1, MSG_NOSIGNAL) < 0
        || send (fd, password, strlen (password), MSG_NOSIGNAL) < 0 || send (fd, "\n", 1, MSG_NOSIGNAL) < 0) {
        close (fd);
        return half_moved (user) ? PAM_AUTH_ERR : PAM_IGNORE;
    }

    FILE *replies = fdopen (fd, "r");
    if (!replies) {
        close (fd);
        return PAM_AUTH_ERR;
    }
    char line[512];
    int result = -1;
    while (result < 0 && fgets (line, sizeof line, replies)) {
        line[strcspn (line, "\n")] = '\0';
        if (strcmp (line, "ok") == 0 || strcmp (line, "skip") == 0) {
            result = PAM_IGNORE;
        } else if (strncmp (line, "fail ", 5) == 0) {
            pam_error (pamh, "%s", line + 5);
            result = PAM_AUTH_ERR;
        } else if (strncmp (line, "stopped ", 8) == 0) {
            pam_info (pamh, "oculus-home-migrate:failed %s", line + 8);
            result = PAM_AUTH_ERR;
        } else if (strncmp (line, "ask ", 4) == 0) {
            char *answer = NULL;
            if (pam_prompt (pamh, PAM_PROMPT_ECHO_ON, &answer, "oculus-home-migrate?:%s", line + 4) != PAM_SUCCESS
                || !answer
                || send (fd, answer, strlen (answer), MSG_NOSIGNAL) < 0 || send (fd, "\n", 1, MSG_NOSIGNAL) < 0) {
                result = PAM_AUTH_ERR;
            }
            free (answer);
        } else {
            pam_info (pamh, "oculus-home-migrate:%s", line);
        }
    }
    fclose (replies);
    if (result < 0) {
        result = half_moved (user) ? PAM_AUTH_ERR : PAM_IGNORE;
    }
    /* Do not let a failure here fall through to a login on a half moved home */
    return result;
}

int pam_sm_setcred (pam_handle_t *pamh, int flags, int argc, const char **argv) {
    return PAM_IGNORE;
}

int pam_sm_acct_mgmt (pam_handle_t *pamh, int flags, int argc, const char **argv) {
    const char *user = NULL;
    if (pam_get_user (pamh, &user, NULL) != PAM_SUCCESS || !user || !valid_name (user) || !half_moved (user)) {
        return PAM_IGNORE;
    }
    pam_error (pamh, "Your home folder is being migrated. Sign in at this computer's login screen to finish.");
    return PAM_PERM_DENIED;
}
