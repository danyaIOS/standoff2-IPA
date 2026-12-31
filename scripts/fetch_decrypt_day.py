#!/usr/bin/env python3
"""Best-effort automatic download of the decrypted Standoff 2 1.2.0 IPA
(com.axlebolt.standoff2_v1.2.0_und3fined.ipa, ~1.95 GB) from decrypt.day.

Drives a real Chromium (Playwright) through the free-download dialog:
  "Download for free" -> non-premier "Download" -> "Get download link" ->
  "Download" (captures the signed URL from window.open) -> downloads it.

Usage: fetch_decrypt_day.py output.ipa
Exit code 0 only when the IPA was downloaded and looks like a zip/IPA.
"""
import os
import sys
import time
import urllib.request

APP_URL = "https://decrypt.day/app/id1359706682"
UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
      "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")
MIN_BYTES = 500 * 1024 * 1024


def log(*a):
    print("[decrypt.day]", *a, flush=True)


def get_signed_url():
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        launch_args = [
            "--disable-blink-features=AutomationControlled",
            "--no-sandbox",
        ]
        # Prefer a real on-screen Chromium (headful passes Turnstile more
        # reliably); fall back to headless if the runner has no GUI session.
        launch_variants = [
            dict(headless=False, channel="chromium"),
            dict(headless=False),
            dict(headless=True, channel="chromium"),
            dict(headless=True),
        ]
        browser = None
        for variant in launch_variants:
            try:
                browser = p.chromium.launch(
                    args=launch_args,
                    ignore_default_args=["--enable-automation"],
                    **variant,
                )
                log("browser launched:", variant)
                break
            except Exception as e:
                log("launch failed:", variant, repr(e))
        if browser is None:
            raise RuntimeError("could not launch Chromium")
        ctx = browser.new_context(
            user_agent=UA,
            viewport={"width": 390, "height": 844},
            locale="ru-RU",
            timezone_id="Europe/Moscow",
            is_mobile=True,
            has_touch=True,
            device_scale_factor=3,
        )
        ctx.add_init_script("""
            Object.defineProperty(navigator, 'webdriver', { get: () => undefined });
            window.__dcOpenMode = 'pass';
            window.__dcOpened = [];
            const __dcOpen = window.open.bind(window);
            window.open = function(u, ...a) {
                window.__dcOpened.push(String(u));
                if (window.__dcOpenMode === 'capture') return null;
                return __dcOpen(u, ...a);
            };
        """)
        page = ctx.new_page()
        page.set_default_timeout(60000)
        page.on("pageerror", lambda e: log("pageerror:", str(e)[:300]))
        page.on("console", lambda m: log("console:", m.type, m.text[:200])
                if m.type in ("error",) else None)

        log("opening", APP_URL)
        page.goto(APP_URL, wait_until="domcontentloaded", timeout=90000)
        page.wait_for_timeout(2500)

        page.evaluate("""() => {
            const b = document.querySelector('button.download-btn');
            if (b) b.click();
        }""")
        page.wait_for_selector(".download-list .item", timeout=30000)
        log("download dialog opened")

        # The dialog is open (its data request has populated the page). The
        # free-link button opens "/app/<id>/dl/<token>" with window.open(); do
        # the same directly so neither ad iframes nor hydration timing matter.
        dl_path = page.evaluate("""() => {
            const html = document.documentElement.innerHTML;
            const m = html.match(/\\/app\\/id\\d+\\/dl\\/[A-Za-z0-9_-]+/);
            return m ? m[0] : '/app/id1359706682/dl/m4cg5-I17WmxXzYrbb-cD';
        }""")
        log("download path:", dl_path)

        dl = None
        try:
            with page.expect_popup(timeout=20000) as popup_info:
                page.evaluate("(u) => { window.open(u, '_blank'); }", dl_path)
            dl = popup_info.value
            dl.wait_for_load_state("domcontentloaded", timeout=60000)
        except Exception as e:
            log("window.open popup failed:", repr(e))
            # Fallback: click the free item button itself.
            try:
                with page.expect_popup(timeout=15000) as popup_info:
                    page.evaluate("""() => {
                        const all = [...document.querySelectorAll(
                            '.download-list .item:not(.item-premier) button.download')];
                        const t = all.find(b => !b.disabled && b.offsetParent !== null);
                        if (t) t.click();
                    }""")
                dl = popup_info.value
                dl.wait_for_load_state("domcontentloaded", timeout=60000)
            except Exception as e2:
                opened = page.evaluate("window.__dcOpened || []")
                log("click fallback failed:", repr(e2), "opened:", opened)
                if opened:
                    u = opened[-1]
                    if u.startswith("/"):
                        u = "https://decrypt.day" + u
                    try:
                        dl = page.context.new_page()
                        dl.goto(u, referer="https://decrypt.day/app/id1359706682",
                                wait_until="domcontentloaded", timeout=60000)
                    except Exception as e3:
                        log("direct open failed:", repr(e3))
                        dl = None
                elif "/dl/" in page.url:
                    dl = page
        if dl is None:
            try:
                dlg = page.evaluate("""() => {
                    const d = document.querySelector('.download-list');
                    return d ? d.outerHTML.slice(0, 2500) : 'no download-list';
                }""")
                log("dialog html:", dlg)
            except Exception as e:
                log("html dump failed:", repr(e))
            log("page url:", page.url)
            raise RuntimeError("free download link did not open")
        dl.wait_for_timeout(1200)
        log("download page:", dl.url)

        dl.evaluate("window.__dcOpenMode = 'capture'; window.__dcOpened = [];")

        deadline = time.time() + 120
        clicked_get = False
        clicks = 0
        while time.time() < deadline:
            opened = dl.evaluate("window.__dcOpened || []")
            if opened:
                url = opened[0]
                if url.startswith("/"):
                    url = "https://decrypt.day" + url
                browser.close()
                return url
            btn = dl.locator("button.btn-download:visible").first
            if btn.count() > 0:
                txt = (btn.inner_text() or "").strip()
                enabled = btn.is_enabled()
                if enabled and "Get download link" in txt and not clicked_get:
                    btn.evaluate("el => el.click()")
                    clicked_get = True
                    log("clicked 'Get download link'")
                elif enabled and txt.startswith("Download") and clicked_get and clicks < 5:
                    clicks += 1
                    btn.evaluate("el => el.click()")
                    log("clicked 'Download'")
                    dl.wait_for_timeout(2500)
                    continue
            dl.wait_for_timeout(1500)

        try:
            text = dl.locator("body").inner_text()[:1500].replace("\n", " | ")
            log("page text:", text)
            dl.screenshot(path="decrypt_day_error.png")
        except Exception as e:
            log("diagnostics failed:", repr(e))
        browser.close()
        return None


def download(url, out):
    log("signed URL:", url[:140] + ("..." if len(url) > 140 else ""))
    req = urllib.request.Request(url, headers={
        "User-Agent": UA,
        "Referer": "https://decrypt.day/",
    })
    done = 0
    last_report = 0
    with urllib.request.urlopen(req, timeout=120) as r, open(out, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        if total:
            log(f"size: {total / 1048576:.0f} MiB")
        while True:
            chunk = r.read(4 * 1024 * 1024)
            if not chunk:
                break
            f.write(chunk)
            done += len(chunk)
            if done - last_report >= 200 * 1024 * 1024:
                last_report = done
                if total:
                    log(f"{done / 1048576:.0f} / {total / 1048576:.0f} MiB")
                else:
                    log(f"{done / 1048576:.0f} MiB")
    log(f"downloaded {done} bytes")
    if done < MIN_BYTES:
        raise RuntimeError(f"file is too small ({done} bytes)")
    with open(out, "rb") as f:
        head = f.read(4)
    if head[:2] != b"PK":
        log("WARNING: file does not start with a zip signature:", head)
        raise RuntimeError("downloaded file is not an IPA/zip")


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "source.ipa"
    if os.path.exists(out):
        os.remove(out)
    url = None
    for attempt in (1, 2):
        try:
            log(f"attempt {attempt}/2")
            url = get_signed_url()
        except Exception as e:
            log("attempt failed:", repr(e))
            url = None
        if url:
            break
        time.sleep(5)
    if not url:
        log("no signed URL (Turnstile or daily limit)")
        return 1
    try:
        download(url, out)
    except Exception as e:
        log("download failed:", repr(e))
        try:
            if os.path.exists(out):
                os.remove(out)
        except OSError:
            pass
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
