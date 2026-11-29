"""Tests for happy_live_frames, run inside the controller image (make browser-patch-test).

python -m unittest test_happy_live_frames, from /app, with this directory on PYTHONPATH and
HAPPY_LIVE_FRAMES_NO_AUTOLOAD=1 (the tests apply the patch themselves).
"""

from __future__ import annotations

import asyncio
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock
from unittest.mock import AsyncMock, MagicMock

os.environ.setdefault("HAPPY_LIVE_FRAMES_NO_AUTOLOAD", "1")

import happy_live_frames as hlf  # noqa: E402
from app.browser import page_read  # noqa: E402
from app.browser.page_provenance import PageProvenance  # noqa: E402
from app.browser.services import observation  # noqa: E402
from app.browser.services.observation import SHARE_FRAME_LABEL, BrowserObservationService  # noqa: E402

UPSTREAM_SHARE = BrowserObservationService.share_snapshot
UPSTREAM_LIGHT = BrowserObservationService.light_snapshot
hlf.apply()

RAW = b"RAW-UNSCRUBBED"


class FakePage:
    def __init__(self, artifact_dir: Path) -> None:
        self.url = "https://example.com/one"
        self.artifact_dir = artifact_dir
        self.shots = 0
        self.hang = False
        self.fail = False
        self.seen_in_artifacts: list[list[str]] = []

    async def screenshot(self, *, path: str, full_page: bool = False, timeout: float | None = None) -> bytes:
        self.shots += 1
        if self.hang:
            await asyncio.sleep(30)
        if self.fail:
            raise RuntimeError("Target crashed")
        Path(path).write_bytes(RAW + str(self.shots).encode())
        return b""

    async def title(self) -> str:
        return "Title " + self.url

    async def aria_snapshot(self, **_: object) -> str:
        return ""

    def is_closed(self) -> bool:
        return False

    async def bring_to_front(self) -> None:
        self.fronted = getattr(self, "fronted", 0) + 1
        self.visibility = "visible"

    async def evaluate(self, script: str) -> dict:
        assert "visibilityState" in script and "outerHeight" in script
        # A maximized 1920x1200 window at (0, 0) with 120 px of browser UI above the page.
        geometry = getattr(self, "geometry", None)
        if geometry is None:
            geometry = {"screenX": 0, "screenY": 0, "outerWidth": 1920, "outerHeight": 1200,
                        "innerWidth": 1920, "innerHeight": 1080, "dpr": 1}
        return {"visibility": getattr(self, "visibility", "visible"), **geometry}


class Scrubber:
    def __init__(self) -> None:
        self.screenshot_enabled = True
        self.screenshot_strict = False
        self.audit_report = False
        self.raise_on_scrub = False
        self.artifact_dir: Path | None = None
        self.raw_visible_during_scrub: list[str] = []

    def screenshot(self, raw: bytes, blocks: list) -> tuple[bytes, list]:
        # While the image is being scrubbed, nothing unscrubbed may sit where a route can serve it.
        if self.artifact_dir is not None:
            for p in self.artifact_dir.glob("*.png"):
                if p.read_bytes().startswith(RAW):
                    self.raw_visible_during_scrub.append(p.name)
        if self.raise_on_scrub:
            raise ValueError("decoder")
        return b"SCRUBBED:" + raw, [{"kind": "email"}]

    def build_audit_report(self, *_: object) -> dict:
        return {}


def make(tmp: Path) -> tuple[BrowserObservationService, SimpleNamespace]:
    artifact_dir = tmp / "artifacts" / "s1"
    artifact_dir.mkdir(parents=True)
    page = FakePage(artifact_dir)
    session = SimpleNamespace(id="s1", artifact_dir=artifact_dir, lock=asyncio.Lock(), page=page, last_screenshot=None)
    scrubber = Scrubber()
    scrubber.artifact_dir = artifact_dir
    counter = {"n": 0}

    async def capture(target: SimpleNamespace, label: str) -> dict[str, str]:
        counter["n"] += 1
        path = target.artifact_dir / f"20260101T00000{counter['n']:03d}Z-{label}.png"
        path.write_bytes(RAW + b"locked")
        return {"path": str(path), "url": f"/artifacts/s1/{path.name}"}

    manager = SimpleNamespace(
        get_session=AsyncMock(return_value=session),
        _capture_screenshot=AsyncMock(side_effect=capture),
        _assert_page_allowed=MagicMock(),
        _page_refused=MagicMock(return_value=False),
        page_provenance=PageProvenance(),
        pii_scrubber=scrubber,
        ocr=SimpleNamespace(
            extract_from_image=AsyncMock(return_value={"available": True, "redaction_blocks": [{"text": "x"}]})
        ),
        settings=SimpleNamespace(pii_scrub_action_screenshots=True),
        element_ids=SimpleNamespace(evaluate=AsyncMock(return_value={"title": "Light"})),
    )
    return BrowserObservationService(manager=manager), session


def scrubbed(path: str) -> bool:
    return Path(path).read_bytes().startswith(b"SCRUBBED:")


class Base(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.service, self.session = make(self.tmp)
        self.page = self.session.page
        self.scrubber = self.service.manager.pii_scrubber

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def artifact_pngs(self) -> list[Path]:
        return sorted(Path(self.session.artifact_dir).glob("*.png"))

    def assert_nothing_raw_served(self) -> None:
        for p in self.artifact_pngs():
            self.assertFalse(p.read_bytes().startswith(RAW), f"unscrubbed image in the artifact dir: {p.name}")
        self.assertEqual(self.scrubber.raw_visible_during_scrub, [])


class VerifyTests(unittest.TestCase):
    def test_the_image_is_the_pinned_one(self) -> None:
        hlf.verify()

    def _copy_app(self) -> Path:
        import app as pkg

        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        shutil.copytree(Path(pkg.__file__).parent, tmp / "app", ignore=shutil.ignore_patterns("__pycache__"))
        return tmp / "app"

    def test_another_version_is_refused(self) -> None:
        app_dir = self._copy_app()
        (app_dir / "version.py").write_text('__version__ = "1.15.0"\n')
        with self.assertRaisesRegex(hlf.PatchMismatch, "1.15.0"):
            hlf.verify(app_dir)

    def test_a_changed_file_is_refused(self) -> None:
        for rel in hlf.EXPECTED_SHA256:
            app_dir = self._copy_app()
            with open(app_dir / rel, "a") as fh:
                fh.write("\n# changed\n")
            with self.assertRaisesRegex(hlf.PatchMismatch, rel):
                hlf.verify(app_dir)


class LockFreeTests(Base):
    async def test_takes_the_lock_serves_a_scrubbed_frame_and_caches_it(self) -> None:
        result = await self.service.share_snapshot("s1")
        self.assertTrue(scrubbed(result["screenshot_path"]))
        self.assertEqual(result["title"], "Title https://example.com/one")
        self.assertEqual(getattr(self.session, hlf._FRAME_ATTR).path, result["screenshot_path"])
        self.assertEqual(self.page.shots, 1)
        self.assertIsNone(self.session.last_screenshot)
        self.assert_nothing_raw_served()

    async def test_holds_the_lock_while_it_captures(self) -> None:
        seen = []
        original = self.page.screenshot

        async def shot(**kw: object) -> bytes:
            seen.append(self.session.lock.locked())
            return await original(**kw)

        self.page.screenshot = shot
        await self.service.share_snapshot("s1")
        self.assertEqual(seen, [True])
        self.assertFalse(self.session.lock.locked())

    async def test_an_unscrubbed_frame_is_deleted_not_served(self) -> None:
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "tesseract_not_found"}
        with self.assertRaises(RuntimeError):
            await self.service.share_snapshot("s1")
        self.assertEqual(self.artifact_pngs(), [])
        self.assertIsNone(getattr(self.session, hlf._FRAME_ATTR, None))

    async def test_an_unscrubbed_frame_falls_back_to_the_last_scrubbed_one(self) -> None:
        first = await self.service.share_snapshot("s1")
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "tesseract_not_found"}
        second = await self.service.share_snapshot("s1")
        self.assertEqual(second["screenshot_path"], first["screenshot_path"])
        self.assert_nothing_raw_served()

    async def test_scrubbing_off_is_upstream_unchanged(self) -> None:
        self.scrubber.screenshot_enabled = False
        await self.session.lock.acquire()
        poll = asyncio.ensure_future(self.service.share_snapshot("s1"))
        await asyncio.sleep(0.2)
        self.assertFalse(poll.done(), "with scrubbing off the poll waits for the lock, as upstream")
        self.assertEqual(self.page.shots, 0)
        self.session.lock.release()
        await poll


class HeldLockTests(Base):
    async def asyncSetUp(self) -> None:
        await self.session.lock.acquire()  # an action holds the session

    async def asyncTearDown(self) -> None:
        if self.session.lock.locked():
            self.session.lock.release()
        task = getattr(self.session, hlf._TASK_ATTR, None)
        if task is not None and not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    async def test_a_poll_does_not_wait_for_the_action(self) -> None:
        result = await asyncio.wait_for(self.service.share_snapshot("s1"), timeout=1.0)
        self.assertTrue(scrubbed(result["screenshot_path"]))
        self.assertEqual(Path(result["screenshot_path"]).parent, Path(self.session.artifact_dir))
        self.assertTrue(result["screenshot_path"].endswith(f"-{SHARE_FRAME_LABEL}.png"))
        self.assertEqual(self.page.shots, 1)
        self.assertIsNone(self.session.last_screenshot)  # the agent's last screenshot is not touched
        self.assert_nothing_raw_served()

    async def test_follows_navigation_while_the_lock_is_held(self) -> None:
        first = await self.service.share_snapshot("s1")
        self.page.url = "https://example.com/two"
        await asyncio.sleep(hlf.MIN_CAPTURE_INTERVAL_SECONDS + 0.05)
        second = await self.service.share_snapshot("s1")
        self.assertNotEqual(first["screenshot_path"], second["screenshot_path"])
        self.assertEqual(second["url"], "https://example.com/two")
        self.assertEqual(second["title"], "Title https://example.com/two")

    async def test_raw_capture_never_lands_in_the_artifact_dir(self) -> None:
        self.scrubber.screenshot = MagicMock(side_effect=self.scrubber.screenshot)
        await self.service.share_snapshot("s1")
        self.assert_nothing_raw_served()
        pending = hlf._pending_dir(self.session)
        self.assertFalse(str(pending).startswith(str(self.tmp / "artifacts")))
        self.assertEqual(list(pending.iterdir()), [])

    async def test_ocr_unavailable_serves_the_cached_frame_never_the_raw_one(self) -> None:
        cached = await self.service.share_snapshot("s1")
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "x"}
        await asyncio.sleep(hlf.MIN_CAPTURE_INTERVAL_SECONDS + 0.05)
        again = await self.service.share_snapshot("s1")
        self.assertEqual(again["screenshot_path"], cached["screenshot_path"])
        self.assertEqual(self.page.shots, 2)
        self.assert_nothing_raw_served()
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])

    async def test_ocr_unavailable_with_no_cache_is_an_error(self) -> None:
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "x"}
        with self.assertRaises(RuntimeError):
            await self.service.share_snapshot("s1")
        self.assertEqual(self.artifact_pngs(), [])

    async def test_scrubbing_off_mid_action_does_nothing_new(self) -> None:
        self.scrubber.screenshot_enabled = False
        poll = asyncio.ensure_future(self.service.share_snapshot("s1"))
        await asyncio.sleep(0.2)
        self.assertFalse(poll.done())
        self.assertEqual(self.page.shots, 0)
        poll.cancel()
        await asyncio.gather(poll, return_exceptions=True)

    async def test_a_failed_redaction_is_not_served(self) -> None:
        cached = await self.service.share_snapshot("s1")
        self.scrubber.raise_on_scrub = True
        await asyncio.sleep(hlf.MIN_CAPTURE_INTERVAL_SECONDS + 0.05)
        again = await self.service.share_snapshot("s1")
        self.assertEqual(again["screenshot_path"], cached["screenshot_path"])
        self.assertEqual(self.page.shots, 2)
        self.assert_nothing_raw_served()

    async def test_strict_withhold_is_not_served(self) -> None:
        self.scrubber.screenshot_strict = True
        self.scrubber.raise_on_scrub = True
        with self.assertRaises(RuntimeError):
            await self.service.share_snapshot("s1")
        self.assert_nothing_raw_served()

    async def test_a_stuck_capture_serves_the_cached_frame(self) -> None:
        cached = await self.service.share_snapshot("s1")
        self.page.hang = True
        original = hlf.HELD_WAIT_SECONDS
        hlf_module_globals = hlf.build.__globals__
        hlf_module_globals["HELD_WAIT_SECONDS"] = 0.2
        try:
            await asyncio.sleep(hlf.MIN_CAPTURE_INTERVAL_SECONDS + 0.05)
            again = await asyncio.wait_for(self.service.share_snapshot("s1"), timeout=1.0)
        finally:
            hlf_module_globals["HELD_WAIT_SECONDS"] = original
        self.assertEqual(again["screenshot_path"], cached["screenshot_path"])

    async def test_a_failed_screenshot_serves_the_cached_frame(self) -> None:
        cached = await self.service.share_snapshot("s1")
        self.page.fail = True
        await asyncio.sleep(hlf.MIN_CAPTURE_INTERVAL_SECONDS + 0.05)
        again = await self.service.share_snapshot("s1")
        self.assertEqual(again["screenshot_path"], cached["screenshot_path"])

    async def test_concurrent_polls_share_one_capture(self) -> None:
        results = await asyncio.gather(*(self.service.share_snapshot("s1") for _ in range(5)))
        self.assertEqual(self.page.shots, 1)
        self.assertEqual(len({r["screenshot_path"] for r in results}), 1)

    async def test_a_refused_page_is_refused_and_the_cache_dropped(self) -> None:
        await self.service.share_snapshot("s1")
        self.service.manager._assert_page_allowed.side_effect = PermissionError("refused")
        with self.assertRaises(PermissionError):
            await self.service.share_snapshot("s1")

    async def test_a_page_that_moves_during_the_capture_is_refused(self) -> None:
        refused = {"now": False}
        self.service.manager._page_refused.side_effect = lambda page: refused["now"]
        original = self.page.screenshot

        async def moving(**kw: object) -> bytes:
            out = await original(**kw)
            refused["now"] = True
            return out

        self.page.screenshot = moving
        with self.assertRaises(PermissionError):
            await self.service.share_snapshot("s1")
        self.assertIsNone(getattr(self.session, hlf._FRAME_ATTR, None))
        self.assertEqual(self.artifact_pngs(), [])
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])


class LightSnapshotTests(Base):
    async def test_a_redacted_action_snapshot_becomes_the_live_frame(self) -> None:
        result = await self.service.light_snapshot(self.session, label="before-click")
        frame = getattr(self.session, hlf._FRAME_ATTR)
        self.assertNotEqual(frame.path, result["screenshot_path"])  # a copy, pruned with share frames
        self.assertTrue(frame.path.endswith(f"-{SHARE_FRAME_LABEL}.png"))
        self.assertTrue(scrubbed(frame.path))
        self.assertEqual(frame.title, "Light")
        # And a held-lock poll that finds the capture failing serves it.
        await self.session.lock.acquire()
        try:
            self.page.fail = True
            snap = await self.service.share_snapshot("s1")
        finally:
            self.session.lock.release()
        self.assertEqual(snap["screenshot_path"], frame.path)

    async def test_an_unscrubbed_action_snapshot_is_not_kept(self) -> None:
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "x"}
        await self.service.light_snapshot(self.session, label="before-click")
        self.assertIsNone(getattr(self.session, hlf._FRAME_ATTR, None))

    async def test_action_snapshots_left_unredacted_by_setting_are_not_kept(self) -> None:
        self.service.manager.settings.pii_scrub_action_screenshots = False
        await self.service.light_snapshot(self.session, label="before-click")
        self.assertIsNone(getattr(self.session, hlf._FRAME_ATTR, None))

    async def test_the_result_is_upstreams(self) -> None:
        patched = await self.service.light_snapshot(self.session, label="before-click")
        plain = await UPSTREAM_LIGHT(self.service, self.session, label="before-click")
        self.assertEqual(set(patched), set(plain))


def png(width: int = 1920, height: int = 1200, tail: bytes = b"") -> bytes:
    import struct

    return hlf.PNG_SIGNATURE + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", width, height) + b"\x08\x02\x00\x00\x00" + tail


def sha(data: bytes) -> str:
    import hashlib

    return hashlib.sha256(data).hexdigest()


def cap(data: bytes | None = None, rect: dict | None = None, panel: int = 0, at: str | None = None) -> dict:
    """screen_scrub's capture arguments as the launcher hands them over: the PNG, its sha256 and the
    capture's meta. Default: the whole 1920x1200 screen (desktop view); panel 0, as the fake window
    fills the screen."""
    from datetime import UTC, datetime

    rect = rect or {"x": 0, "y": 0, "width": 1920, "height": 1200}
    data = png(rect["width"], rect["height"]) if data is None else data
    return {
        "png": data,
        "raw_sha256": sha(data),
        "capture": {
            "captured_at": at or hlf.iso(datetime.now(UTC)),
            "tz": "America/Toronto",
            "screen": {"width": 1920, "height": 1200},
            "capture_rect": rect,
            "panel_px": panel,
        },
    }


class ScreenBase(Base):
    def setUp(self) -> None:
        super().setUp()
        m = self.service.manager
        m.observation = self.service
        m._shown_url = lambda page: page.url
        counter = {"n": 0}

        def target(session: SimpleNamespace, label: str) -> dict[str, str]:
            counter["n"] += 1
            name = f"20260101T00000{counter['n']:03d}Z-{label}.png"
            return {"path": str(Path(session.artifact_dir) / name), "url": f"/artifacts/{session.id}/{name}"}

        m.artifacts = SimpleNamespace(screenshot_target=target)
        m.audit = SimpleNamespace(append=AsyncMock())
        # The scrubber sees PNGs here, so it marks them by what it was handed, not by RAW.
        self.scrubbed_blocks: list = []

        def scrub(raw: bytes, blocks: list) -> tuple[bytes, list]:
            self.scrubbed_blocks.append(blocks)
            return raw + b"SCRUBBED", [{"kind": "email"}]

        self.scrubber.screenshot = scrub

    async def shoot(self, redact: bool = True, **kw: object) -> dict:
        front = await hlf.screen_front(self.service.manager, "s1", redact=redact, **kw)
        return await hlf.screen_scrub(
            self.service.manager, "s1", token=front["token"], **cap(rect=front["capture_rect"]), label="evidence 1",
            redact=redact,
        )

    def audits(self) -> list[dict]:
        return [c.kwargs for c in self.service.manager.audit.append.call_args_list]

    @staticmethod
    def word(text: str, x: int, y: int, w: int = 80, h: int = 14) -> dict:
        return {"text": text, "bbox": {"x": x, "y": y, "width": w, "height": h}, "line": [1, 1, 1]}


class ScreenTests(ScreenBase):
    async def test_the_address_bar_is_never_redacted_and_the_page_is(self) -> None:
        url_word = self.word("user@example.com", 300, 60)  # in the address bar
        tab_word = self.word("Inbox", 40, 10)  # in the tab strip
        page_word = self.word("jane@example.com", 300, 400)  # in the page
        straddling = self.word("x@y.z", 300, 110, h=30)  # reaches into the page: stays
        self.service.manager.ocr.extract_from_image.return_value = {
            "available": True,
            "redaction_blocks": [url_word, tab_word, page_word, straddling],
            "blocks": [url_word, page_word],
        }
        seen_ocr = []
        real = self.service._scrub_screenshot_if_needed

        async def spy(session, shot, ocr):
            seen_ocr.append(ocr)
            return await real(session, shot, ocr)

        self.service._scrub_screenshot_if_needed = spy
        out = await self.shoot()
        self.assertEqual(out["chrome_strip"], {"x": 0, "y": 0, "width": 1920, "height": 120, "source": "window"})
        self.assertEqual(seen_ocr[0]["redaction_blocks"], [page_word, straddling])
        self.assertEqual(seen_ocr[0]["blocks"], [page_word])
        self.assertEqual(self.scrubbed_blocks, [[page_word, straddling]])
        self.assertEqual((out["redaction"], out["pii_scrubbed"]), ("on", True))

    async def test_only_the_address_bar_words_means_nothing_to_redact(self) -> None:
        # With every word in the strip, redaction must not fall back to the unfiltered "blocks".
        url_word = self.word("user@example.com", 300, 60)
        self.service.manager.ocr.extract_from_image.return_value = {
            "available": True, "redaction_blocks": [url_word], "blocks": [url_word]
        }
        out = await self.shoot()
        self.assertEqual(self.scrubbed_blocks, [])
        self.assertTrue(out["pii_scrubbed"])

    def test_the_strip_follows_the_window(self) -> None:
        g = {"screenX": 100, "screenY": 50, "outerWidth": 800, "outerHeight": 600,
             "innerWidth": 800, "innerHeight": 500, "dpr": 2}
        self.assertEqual(
            hlf.chrome_strip(hlf._geometry(g), 3840, 2400),
            {"x": 200, "y": 100, "width": 1600, "height": 200, "source": "window"},
        )
        for bad in (None, {**g, "dpr": None}, {**g, "innerHeight": 600}, {**g, "innerHeight": -1000}):
            strip = hlf.chrome_strip(hlf._geometry(bad) if bad else None, 1920, 1200)
            self.assertEqual(strip, {"x": 0, "y": 0, "width": 1920, "height": hlf.CHROME_STRIP_FALLBACK_PX, "source": "fallback"})

    async def test_a_window_that_moved_between_the_steps_is_refused(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        self.page.geometry = {"screenX": 0, "screenY": 0, "outerWidth": 1920, "outerHeight": 1200,
                              "innerWidth": 1920, "innerHeight": 1000, "dpr": 1}
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(cm.exception.code, "moved")
        self.assertEqual(self.artifact_pngs(), [])

    async def test_redact_false_files_the_capture_as_it_was_and_audits_it(self) -> None:
        out = await self.shoot(redact=False)
        self.assertEqual((out["pii_scrubbed"], out["redaction"]), (False, "off_by_request"))
        self.assertEqual(Path(out["screenshot_path"]).read_bytes(), png())
        self.service.manager.ocr.extract_from_image.assert_not_called()
        [audit] = self.audits()
        self.assertEqual(audit["event_type"], "evidence_screenshot")
        self.assertEqual(audit["details"]["redacted"], False)
        self.assertEqual(audit["details"]["redaction"], "off_by_request")
        self.assertEqual(audit["details"]["scope"], "screen")
        self.assertEqual(audit["details"]["screenshot_url"], out["screenshot_url"])

    async def test_a_redacted_shot_is_audited_as_redacted(self) -> None:
        await self.shoot()
        [audit] = self.audits()
        self.assertEqual((audit["details"]["redacted"], audit["details"]["redaction"]), (True, "on"))

    async def test_strict_mode_refuses_redact_false_at_both_steps(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1", redact=False)
        self.scrubber.screenshot_strict = True
        for call in (
            lambda: hlf.screen_front(self.service.manager, "s1", redact=False),
            lambda: hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap(), redact=False),
        ):
            with self.assertRaises(hlf.ScreenRefused) as cm:
                await call()
            self.assertEqual((cm.exception.status, cm.exception.code), (403, "redaction_required"))
        self.assertEqual(self.artifact_pngs(), [])

    async def test_an_unredacted_shot_that_cannot_be_audited_is_not_kept(self) -> None:
        self.service.manager.audit.append.side_effect = OSError("disk")
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await self.shoot(redact=False)
        self.assertEqual(cm.exception.code, "audit_failed")
        self.assertEqual(self.artifact_pngs(), [])
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])
        # A redacted one is kept: the audit is its record, not its permission.
        out = await self.shoot()
        self.assertTrue(Path(out["screenshot_path"]).is_file())

    async def page_setup(self) -> None:
        m = self.service.manager

        async def raw(session, label):
            path = Path(session.artifact_dir) / f"20260101T000000Z-{label}.png"
            path.write_bytes(png(1280, 800))
            return {"path": str(path), "url": f"/artifacts/s1/{path.name}"}

        m._capture_screenshot = AsyncMock(side_effect=raw)

    async def test_page_shot_redacts_by_default_and_not_on_request(self) -> None:
        await self.page_setup()
        out = await hlf.page_shot(self.service.manager, "s1", label="p")
        self.assertEqual((out["redaction"], out["pii_scrubbed"], out["width"]), ("on", True, 1280))
        self.service.manager.ocr.extract_from_image.assert_called_once()
        self.service.manager.ocr.extract_from_image.reset_mock()
        out = await hlf.page_shot(self.service.manager, "s1", label="p", redact=False)
        self.assertEqual((out["redaction"], out["pii_scrubbed"]), ("off_by_request", False))
        self.assertEqual(Path(out["screenshot_path"]).read_bytes(), png(1280, 800))
        self.service.manager.ocr.extract_from_image.assert_not_called()
        self.assertEqual([a["details"]["redaction"] for a in self.audits()], ["on", "off_by_request"])
        self.assertEqual({a["details"]["scope"] for a in self.audits()}, {"page"})
        self.assertFalse(self.session.lock.locked())

    async def test_page_shot_refusals(self) -> None:
        await self.page_setup()
        self.scrubber.screenshot_strict = True
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.page_shot(self.service.manager, "s1", redact=False)
        self.assertEqual(cm.exception.code, "redaction_required")
        self.scrubber.screenshot_strict = False

        async def moving(session, label):
            path = Path(session.artifact_dir) / "20260101T000000Z-moved.png"
            path.write_bytes(png())
            session.page = FakePage(session.artifact_dir)  # another tab meanwhile
            return {"path": str(path), "url": "/artifacts/s1/x.png"}

        self.service.manager._capture_screenshot = AsyncMock(side_effect=moving)
        with self.assertRaises(PermissionError):
            await hlf.page_shot(self.service.manager, "s1", redact=False)
        self.assertEqual(self.artifact_pngs(), [])
        self.assertFalse(self.session.lock.locked())

    async def test_brings_the_tab_forward_and_files_a_scrubbed_artifact(self) -> None:
        self.page.visibility = "hidden"
        out = await self.shoot()
        self.assertEqual(self.page.fronted, 1)
        self.assertEqual(out["url"], "https://example.com/one")
        self.assertEqual(out["title"], "Title https://example.com/one")
        self.assertEqual((out["width"], out["height"]), (1920, 1200))
        self.assertTrue(out["pii_scrubbed"])
        self.assertNotIn("screenshot_pii_scrub", out)
        self.assertTrue(out["screenshot_path"].endswith("Z-screen-evidence-1.png"))
        self.assertEqual(out["screenshot_url"], "/artifacts/s1/" + Path(out["screenshot_path"]).name)
        data = Path(out["screenshot_path"]).read_bytes()
        self.assertTrue(data.endswith(b"SCRUBBED"))
        import base64

        self.assertEqual(base64.b64decode(out["png"]), data)
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])
        self.assertFalse(self.session.lock.locked())
        self.assertIsNone(self.session.last_screenshot)

    async def test_ocr_reads_the_image_outside_the_artifact_tree(self) -> None:
        seen = []
        self.service.manager.ocr.extract_from_image.side_effect = lambda path: seen.append(path) or {
            "available": True, "redaction_blocks": [{"text": "x"}]
        }
        await self.shoot()
        self.assertEqual(len(seen), 1)
        self.assertFalse(Path(seen[0]).is_relative_to(self.session.artifact_dir))

    async def test_without_activate_a_tab_not_in_front_is_refused(self) -> None:
        self.page.visibility = "hidden"
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_front(self.service.manager, "s1", activate=False)
        self.assertEqual(cm.exception.code, "not_in_front")
        self.assertEqual(getattr(self.page, "fronted", 0), 0)
        self.assertFalse(self.session.lock.locked())

    async def test_a_tab_that_will_not_come_forward_is_refused(self) -> None:
        async def stuck() -> None:
            self.page.visibility = "hidden"

        self.page.bring_to_front = stuck
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_front(self.service.manager, "s1")
        self.assertEqual(cm.exception.code, "not_in_front")

    async def test_a_page_that_navigated_meanwhile_is_refused_and_nothing_filed(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        self.page.url = "https://example.com/two"
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(cm.exception.code, "moved")
        self.assertEqual(self.artifact_pngs(), [])

    async def test_another_tab_meanwhile_is_refused(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        self.session.page = FakePage(self.session.artifact_dir)
        with self.assertRaises(PermissionError):
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(self.artifact_pngs(), [])

    async def test_a_page_refused_meanwhile_is_refused(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        self.service.manager._page_refused.return_value = True
        with self.assertRaises(PermissionError):
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(self.artifact_pngs(), [])

    async def test_a_page_refused_while_it_is_scrubbed_is_refused_and_the_image_deleted(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")

        def ocr(path: str) -> dict:
            self.service.manager._page_refused.return_value = True
            return {"available": True, "redaction_blocks": [{"text": "x"}]}

        self.service.manager.ocr.extract_from_image.side_effect = ocr
        with self.assertRaises(PermissionError):
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(self.artifact_pngs(), [])
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])
        self.assertFalse(self.session.lock.locked())

    async def test_a_refused_page_is_never_brought_forward(self) -> None:
        self.service.manager._assert_page_allowed.side_effect = PermissionError("refused")
        with self.assertRaises(PermissionError):
            await hlf.screen_front(self.service.manager, "s1")
        self.assertEqual(getattr(self.page, "fronted", 0), 0)

    async def test_a_token_is_used_once_and_expires(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(cm.exception.code, "stale")
        front = await hlf.screen_front(self.service.manager, "s1")
        getattr(self.session, hlf.SCREEN_TOKEN_ATTR)[front["token"]]["at"] -= hlf.SCREEN_TOKEN_SECONDS + 1
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap())
        self.assertEqual(cm.exception.code, "stale")

    async def test_not_a_png_is_refused(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], png=b"GIF89a....")
        self.assertEqual(cm.exception.code, "bad_image")

    async def test_ocr_unavailable_is_disclosed_and_strict_withholds(self) -> None:
        self.service.manager.ocr.extract_from_image.return_value = {"available": False, "error": "tesseract_not_found"}
        out = await self.shoot()
        self.assertFalse(out["pii_scrubbed"])
        self.assertEqual(out["screenshot_pii_scrub"], {"applied": False, "reason": "tesseract_not_found"})
        self.scrubber.screenshot_strict = True
        before = self.artifact_pngs()
        with self.assertRaises(Exception) as cm:
            await self.shoot()
        self.assertIn("withheld", str(cm.exception))
        self.assertEqual(self.artifact_pngs(), before)
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])
        self.assertFalse(self.session.lock.locked())

    async def test_scrubbing_off_files_the_capture_as_is(self) -> None:
        self.scrubber.screenshot_enabled = False
        out = await self.shoot()
        self.assertFalse(out["pii_scrubbed"])
        self.assertEqual(Path(out["screenshot_path"]).read_bytes(), png())
        self.service.manager.ocr.extract_from_image.assert_not_called()

    def test_the_routes(self) -> None:
        import base64

        from fastapi import FastAPI
        from fastapi.testclient import TestClient

        application = FastAPI()
        hlf.install_routes(application, self.service.manager)
        client = TestClient(application)
        front = client.post("/happy/sessions/s1/screen/front", json={"activate": True})
        self.assertEqual(front.status_code, 200)
        token = front.json()["token"]
        bad = client.post("/happy/sessions/s1/screen/scrub", json={"token": token, "png": "%%%"})
        self.assertEqual((bad.status_code, bad.json()["code"]), (400, "bad_request"))
        def body(**kw: object) -> dict:
            c = cap()
            return {"png": base64.b64encode(c["png"]).decode(), "raw_sha256": c["raw_sha256"], "capture": c["capture"], **kw}

        # The capture's hash and meta are required.
        bare = client.post("/happy/sessions/s1/screen/scrub", json={"token": token, "png": body()["png"]})
        self.assertEqual((bare.status_code, bare.json()["code"]), (400, "bad_request"))
        forged = client.post("/happy/sessions/s1/screen/scrub", json=body(token=token, raw_sha256="0" * 64))
        self.assertEqual((forged.status_code, forged.json()["code"]), (400, "raw_hash_mismatch"))
        front = client.post("/happy/sessions/s1/screen/front", json={"activate": True})
        token = front.json()["token"]
        ok = client.post("/happy/sessions/s1/screen/scrub", json=body(token=token, label="x"))
        self.assertEqual(ok.status_code, 200)
        self.assertEqual(ok.json()["url"], "https://example.com/one")
        again = client.post("/happy/sessions/s1/screen/scrub", json=body(token=token))
        self.assertEqual((again.status_code, again.json()["code"]), (409, "stale"))
        self.page.visibility = "hidden"
        held = client.post("/happy/sessions/s1/screen/front", json={"activate": False})
        self.assertEqual((held.status_code, held.json()["code"]), (409, "not_in_front"))
        self.page.visibility = "visible"
        front = client.post("/happy/sessions/s1/screen/front", json={"redact": False}).json()
        raw = client.post("/happy/sessions/s1/screen/scrub", json=body(token=front["token"], redact=False))
        self.assertEqual(raw.json()["redaction"], "off_by_request")
        tab = client.post("/happy/sessions/s1/screen/front", json={"view": "tab"}).json()
        self.assertEqual((tab["view"], tab["capture_rect"]), ("tab", {"x": 0, "y": 0, "width": 1920, "height": 1200}))
        bad = client.post("/happy/sessions/s1/screen/front", json={"view": "window"})
        self.assertEqual((bad.status_code, bad.json()["code"]), (400, "bad_view"))
        bad = client.post("/happy/sessions/s1/screen/scrub", json={"token": "t", "png": "", "redact": "no"})
        self.assertEqual((bad.status_code, bad.json()["code"]), (400, "bad_request"))
        self.scrubber.screenshot_strict = True
        strict = client.post("/happy/sessions/s1/screen/front", json={"redact": False})
        self.assertEqual((strict.status_code, strict.json()["code"]), (403, "redaction_required"))
        strict = client.post("/happy/sessions/s1/page-shot", json={"redact": False})
        self.assertEqual((strict.status_code, strict.json()["code"]), (403, "redaction_required"))
        self.scrubber.screenshot_strict = False
        bad = client.post("/happy/sessions/s1/page-shot", json={"redact": 0})
        self.assertEqual((bad.status_code, bad.json()["code"]), (400, "bad_request"))
        self.service.manager._assert_page_allowed.side_effect = PermissionError("refused")
        refused = client.post("/happy/sessions/s1/screen/front", json={})
        self.assertEqual((refused.status_code, refused.json()["code"]), (403, "page_refused"))
        refused = client.post("/happy/sessions/s1/page-shot", json={})
        self.assertEqual((refused.status_code, refused.json()["code"]), (403, "page_refused"))


PANEL_GEOMETRY = {"screenX": 0, "screenY": 28, "outerWidth": 1920, "outerHeight": 1172,
                  "innerWidth": 1920, "innerHeight": 1085, "dpr": 1}
TAB_RECT = {"x": 0, "y": 28, "width": 1920, "height": 1172}


class ViewTests(ScreenBase):
    """The desktop and tab views: real pixels, a checked capture, and the evidence fields."""

    def setUp(self) -> None:
        super().setUp()
        # The window mode's node: the panel's 28 px on top, the maximized window below it.
        self.page.geometry = dict(PANEL_GEOMETRY)

    async def test_desktop_keeps_the_panel_and_never_redacts_it(self) -> None:
        clock = self.word("Wed 11 Nov 2026 10:00:00", 1700, 6)  # in the panel
        button = self.word("jane@example.com - Inbox", 4, 6)  # the window's button, in the panel
        page_word = self.word("jane@example.com", 300, 400)
        self.service.manager.ocr.extract_from_image.return_value = {
            "available": True, "redaction_blocks": [clock, button, page_word]
        }
        front = await hlf.screen_front(self.service.manager, "s1", view="desktop")
        self.assertEqual((front["view"], front["capture_rect"]), ("desktop", None))
        out = await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap(panel=28))
        self.assertEqual(self.scrubbed_blocks, [[page_word]])
        self.assertEqual(out["chrome_strip"], {"x": 0, "y": 28, "width": 1920, "height": 87, "source": "window"})
        self.assertEqual((out["view"], out["panel_px"], out["evidence_bar_px"]), ("desktop", 28, 28))
        self.assertEqual(out["capture_rect"], {"x": 0, "y": 0, "width": 1920, "height": 1200})
        self.assertEqual((out["width"], out["height"]), (1920, 1200))
        self.assertNotIn("stamp_text", out)

    async def test_tab_is_the_window_rectangle_with_no_panel(self) -> None:
        panel_word = self.word("Wed 11 Nov 2026", 1700, 6)
        self.service.manager.ocr.extract_from_image.return_value = {"available": True, "redaction_blocks": [panel_word]}
        front = await hlf.screen_front(self.service.manager, "s1", view="tab")
        self.assertEqual((front["view"], front["capture_rect"]), ("tab", TAB_RECT))
        out = await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap(rect=TAB_RECT, panel=28))
        # The strip is in the image's own pixels: the window's top is the image's top.
        self.assertEqual(out["chrome_strip"], {"x": 0, "y": 0, "width": 1920, "height": 87, "source": "window"})
        self.assertEqual((out["width"], out["height"]), (1920, 1172))
        self.assertEqual((out["view"], out["evidence_bar_px"], out["panel_px"]), ("tab", 0, 28))
        self.assertEqual(out["capture_rect"], TAB_RECT)
        # No panel in a tab view, so nothing at the top is exempt beyond the browser strip: here,
        # the word lies in the strip and is kept; words below it would be redacted.
        self.assertEqual(self.scrubbed_blocks, [])

    async def test_the_view_defaults_to_screenshot_time_mode(self) -> None:
        old = os.environ.get(hlf.VIEW_ENV)
        self.addCleanup(lambda: os.environ.__setitem__(hlf.VIEW_ENV, old) if old is not None else os.environ.pop(hlf.VIEW_ENV, None))
        os.environ.pop(hlf.VIEW_ENV, None)
        self.assertEqual((await hlf.screen_front(self.service.manager, "s1"))["view"], "desktop")
        os.environ[hlf.VIEW_ENV] = "tab"
        self.assertEqual((await hlf.screen_front(self.service.manager, "s1"))["view"], "tab")
        os.environ[hlf.VIEW_ENV] = "window"
        with self.assertRaises(hlf.PatchMismatch):
            hlf.verify()
        os.environ.pop(hlf.VIEW_ENV)

    async def test_a_bad_view_and_an_unreadable_window_are_refused(self) -> None:
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_front(self.service.manager, "s1", view="window")
        self.assertEqual((cm.exception.status, cm.exception.code), (400, "bad_view"))
        self.page.geometry = {**PANEL_GEOMETRY, "dpr": None}
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_front(self.service.manager, "s1", view="tab")
        self.assertEqual((cm.exception.status, cm.exception.code), (409, "no_window"))
        # The desktop view does not need the window's position.
        await hlf.screen_front(self.service.manager, "s1", view="desktop")

    async def test_an_image_that_is_not_the_capture_is_refused(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1")
        c = cap(panel=28)
        c["png"] = png(tail=b"edited")
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **c)
        self.assertEqual((cm.exception.status, cm.exception.code), (400, "raw_hash_mismatch"))
        front = await hlf.screen_front(self.service.manager, "s1")
        c = cap(panel=28)
        del c["raw_sha256"]
        with self.assertRaises(hlf.ScreenRefused) as cm:
            await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **c)
        self.assertEqual(cm.exception.code, "raw_hash_mismatch")
        self.assertEqual(self.artifact_pngs(), [])

    async def test_a_capture_of_the_wrong_rectangle_is_refused(self) -> None:
        cases = [
            ("desktop", cap(rect=TAB_RECT, panel=28)),  # a desktop view is the whole screen
            ("tab", cap(panel=28)),  # a tab view is the window's rectangle
            ("tab", cap(rect={**TAB_RECT, "y": 0}, panel=28)),
            ("desktop", {**cap(panel=28), "png": png(1920, 1100), "raw_sha256": sha(png(1920, 1100))}),  # size
            ("desktop", {**cap(panel=28), "capture": None}),
            ("desktop", {**cap(at="yesterday")}),
            ("desktop", {**cap(), "capture": {**cap()["capture"], "panel_px": "28"}}),
            ("desktop", {**cap(), "capture": {**cap()["capture"], "capture_rect": {"x": 0, "y": 0, "width": 4000, "height": 1200}}}),
        ]
        for view, c in cases:
            front = await hlf.screen_front(self.service.manager, "s1", view=view)
            with self.assertRaises(hlf.ScreenRefused, msg=view) as cm:
                await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **c)
            self.assertEqual((cm.exception.status, cm.exception.code), (400, "bad_capture"))
        self.assertEqual(self.artifact_pngs(), [])

    async def test_the_audit_records_the_evidence(self) -> None:
        front = await hlf.screen_front(self.service.manager, "s1", view="tab", redact=False)
        c = cap(rect=TAB_RECT, panel=28)
        out = await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **c, redact=False)
        front = await hlf.screen_front(self.service.manager, "s1", view="desktop")
        c2 = cap(panel=28)
        out2 = await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **c2)
        unredacted, redacted = (a["details"] for a in self.audits())
        # Unredacted: filed as captured, so the two hashes agree.
        self.assertEqual(unredacted["raw_sha256"], c["raw_sha256"])
        self.assertEqual(unredacted["filed_sha256"], c["raw_sha256"])
        self.assertEqual((unredacted["view"], unredacted["capture_rect"], unredacted["panel_px"]), ("tab", TAB_RECT, 28))
        self.assertEqual(unredacted["tz"], "America/Toronto")
        # Redacted: the filed image is the scrubbed one, and only its hash says what the raw one was.
        self.assertEqual(redacted["raw_sha256"], c2["raw_sha256"])
        self.assertEqual(redacted["filed_sha256"], sha(Path(out2["screenshot_path"]).read_bytes()))
        self.assertNotEqual(redacted["filed_sha256"], redacted["raw_sha256"])
        self.assertEqual((redacted["view"], redacted["panel_px"], redacted["evidence_bar_px"]), ("desktop", 28, 28))
        for details, result in ((unredacted, out), (redacted, out2)):
            self.assertNotIn("stamp_text", details)
            self.assertNotIn("sha256", details)
            for k in ("captured_at", "tz", "raw_sha256", "filed_sha256", "view", "panel_px", "capture_rect"):
                self.assertEqual(details[k], result[k], k)
        # The raw capture is kept nowhere when it was redacted.
        self.assertEqual([p for p in self.artifact_pngs() if sha(p.read_bytes()) == c2["raw_sha256"]], [])
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])

    async def test_captured_at_is_held_between_the_front_and_now(self) -> None:
        from datetime import UTC, datetime, timedelta

        before = datetime.now(UTC)
        front = await hlf.screen_front(self.service.manager, "s1")
        out = await hlf.screen_scrub(
            self.service.manager, "s1", token=front["token"], **cap(at="2001-01-01T00:00:00Z")
        )
        self.assertGreaterEqual(hlf.parse_iso(out["captured_at"]), before.replace(microsecond=before.microsecond // 1000 * 1000))
        front = await hlf.screen_front(self.service.manager, "s1")
        future = hlf.iso(datetime.now(UTC) + timedelta(hours=1))
        out = await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap(at=future))
        self.assertLess(hlf.parse_iso(out["captured_at"]), datetime.now(UTC) + timedelta(seconds=1))
        self.assertRegex(out["captured_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$")

    async def test_page_shot_audits_its_evidence(self) -> None:
        async def raw(session, label):
            path = Path(session.artifact_dir) / f"20261111T150000123456Z-{label}.png"
            path.write_bytes(png(1280, 800))
            return {"path": str(path), "url": f"/artifacts/s1/{path.name}"}

        self.service.manager._capture_screenshot = AsyncMock(side_effect=raw)
        out = await hlf.page_shot(self.service.manager, "s1", label="p", redact=False)
        self.assertEqual((out["captured_at"], out["evidence_bar_px"]), ("2026-11-11T15:00:00.123Z", 0))
        await hlf.page_shot(self.service.manager, "s1", label="q")
        unredacted, redacted = (a["details"] for a in self.audits())
        self.assertEqual(unredacted["raw_sha256"], sha(png(1280, 800)))
        self.assertEqual(unredacted["filed_sha256"], unredacted["raw_sha256"])
        self.assertNotIn("raw_sha256", redacted)
        self.assertIn("filed_sha256", redacted)
        self.assertEqual(redacted["tz"], hlf.tz_name())
        self.assertNotIn("stamp_text", out)


class TimeTests(unittest.TestCase):
    def test_the_zone(self) -> None:
        old = os.environ.get(hlf.TZ_ENV)
        self.addCleanup(lambda: os.environ.__setitem__(hlf.TZ_ENV, old) if old is not None else os.environ.pop(hlf.TZ_ENV, None))
        os.environ.pop(hlf.TZ_ENV, None)
        self.assertEqual(hlf.check_tz(), "America/Toronto")
        os.environ[hlf.TZ_ENV] = "Europe/Paris"
        self.assertEqual(hlf.check_tz(), "Europe/Paris")
        for bad in ("Mars/Olympus", "../etc/passwd"):
            os.environ[hlf.TZ_ENV] = bad
            with self.assertRaises(hlf.InvalidTimeZone):
                hlf.check_tz()
            with self.assertRaises(hlf.InvalidTimeZone):
                hlf.verify()

    def test_times(self) -> None:
        from datetime import UTC, datetime, timedelta

        at = datetime(2026, 11, 11, 15, 0, 0, 123456, tzinfo=UTC)
        self.assertEqual(hlf.iso(at), "2026-11-11T15:00:00.123Z")
        self.assertEqual(hlf.parse_iso("2026-11-11T15:00:00.123Z"), at.replace(microsecond=123000))
        for bad in (None, 5, "", "2026-11-11T15:00:00", "x" * 65, "yesterday"):
            self.assertIsNone(hlf.parse_iso(bad), bad)
        self.assertEqual(hlf.captured_at_from_name("/a/20261111T150000123456Z-screen-x.png"), at)
        self.assertIsNone(hlf.captured_at_from_name("/a/screen.png"))
        lo, hi = at, at + timedelta(seconds=5)
        self.assertEqual(hlf.clamp(None, lo, hi), lo)
        self.assertEqual(hlf.clamp(at - timedelta(days=1), lo, hi), lo)
        self.assertEqual(hlf.clamp(at + timedelta(days=1), lo, hi), hi)
        self.assertEqual(hlf.clamp(at + timedelta(seconds=2), lo, hi), at + timedelta(seconds=2))

    def test_the_window_rect_and_the_strip_offset(self) -> None:
        g = hlf._geometry({**PANEL_GEOMETRY, "dpr": 2})
        self.assertEqual(hlf.window_rect(g), {"x": 0, "y": 56, "width": 3840, "height": 2344})
        self.assertIsNone(hlf.window_rect(None))
        self.assertIsNone(hlf.window_rect(hlf._geometry({**PANEL_GEOMETRY, "screenX": -8})))
        g = hlf._geometry(PANEL_GEOMETRY)
        self.assertEqual(
            hlf.chrome_strip(g, 1920, 1172, origin=(0, 28)),
            {"x": 0, "y": 0, "width": 1920, "height": 87, "source": "window"},
        )
        self.assertEqual(
            hlf.chrome_strip(None, 1920, 1200, top=28),
            {"x": 0, "y": 28, "width": 1920, "height": hlf.CHROME_STRIP_FALLBACK_PX, "source": "fallback"},
        )


def real_png(width: int = 1920, height: int = 1200) -> bytes:
    """A decodable PNG (the strip re-read crops it), unlike png()'s header-only one."""
    import io

    from PIL import Image

    out = io.BytesIO()
    Image.new("RGB", (width, height), "white").save(out, format="PNG")
    return out.getvalue()


class AddressBarSchemeTests(ScreenBase):
    """address_bar_scheme: a check on the evidence (ShowFullUrlsInAddressBar), never a refusal."""

    # The default window has 120 px of browser UI: the tab strip above y 48, the toolbar below.
    def ocr_by_image(self, whole: dict, strip: dict | None = None) -> list[str]:
        seen: list[str] = []

        def ocr(path: str) -> dict:
            seen.append(path)
            return strip if (strip is not None and path.endswith("-strip.png")) else whole

        self.service.manager.ocr.extract_from_image.side_effect = ocr
        return seen

    async def shoot_png(self, data: bytes, redact: bool = True) -> dict:
        front = await hlf.screen_front(self.service.manager, "s1", redact=redact)
        return await hlf.screen_scrub(self.service.manager, "s1", token=front["token"], **cap(data), redact=redact)

    def test_scheme_seen_reads_only_the_toolbar_row_of_the_strip(self) -> None:
        strip = {"x": 0, "y": 0, "width": 1920, "height": 120}
        url = self.word("https://example.com/one", 300, 70)
        self.assertIs(hlf.scheme_seen({"available": True, "redaction_blocks": [url]}, strip), True)
        for text in ("https:/example.com", "HTTPS;//example.com", "https//example.com"):
            self.assertIs(hlf.scheme_seen({"redaction_blocks": [self.word(text, 300, 70)]}, strip), True, text)
        host_only = self.word("example.com/one", 300, 70)
        self.assertIs(hlf.scheme_seen({"available": True, "redaction_blocks": [host_only]}, strip), False)
        tab = self.word("https://example.com", 40, 10)  # a tab title cannot answer for the URL
        self.assertIs(hlf.scheme_seen({"available": True, "redaction_blocks": [tab]}, strip), False)
        in_page = self.word("https://example.com", 300, 400)
        self.assertIs(hlf.scheme_seen({"available": True, "redaction_blocks": [in_page]}, strip), False)
        self.assertIs(hlf.scheme_seen({"available": True, "blocks": [url]}, strip), True)
        self.assertIsNone(hlf.scheme_seen({"available": False, "error": "tesseract_not_found"}, strip))
        self.assertIsNone(hlf.scheme_seen(None, strip))

    async def test_the_scrub_ocr_that_saw_the_scheme_is_enough(self) -> None:
        url = self.word("https://example.com/one", 300, 70)
        seen = self.ocr_by_image({"available": True, "redaction_blocks": [url]})
        out = await self.shoot()
        self.assertIs(out["address_bar_scheme"], True)
        self.assertEqual(len(seen), 1)
        self.assertEqual(self.scrubbed_blocks, [])  # the URL is still never redacted

    async def test_the_strip_is_read_again_when_the_whole_image_ocr_missed_it(self) -> None:
        url = self.word("https://example.com/one", 600, 140)  # in the enlarged crop's pixels
        seen = self.ocr_by_image({"available": True, "redaction_blocks": []}, {"available": True, "redaction_blocks": [url]})
        out = await self.shoot_png(real_png())
        self.assertIs(out["address_bar_scheme"], True)
        self.assertEqual(len(seen), 2)
        self.assertFalse(Path(seen[1]).is_relative_to(self.session.artifact_dir))
        self.assertFalse(Path(seen[1]).exists())
        self.assertEqual(list(hlf._pending_dir(self.session).iterdir()), [])

    async def test_no_scheme_warns_and_still_files_the_shot(self) -> None:
        host = self.word("example.com/one", 300, 70)
        self.ocr_by_image({"available": True, "redaction_blocks": [host]}, {"available": True, "redaction_blocks": []})
        with self.assertLogs("happy_live_frames", "WARNING") as logs:
            out = await self.shoot_png(real_png())
        self.assertIs(out["address_bar_scheme"], False)
        self.assertIn("ShowFullUrlsInAddressBar", "\n".join(logs.output))
        self.assertTrue(Path(out["screenshot_path"]).exists())
        self.assertEqual(out["redaction"], "on")

    async def test_ocr_off_or_failing_is_unknown(self) -> None:
        off = {"available": False, "enabled": False, "redaction_blocks": []}
        self.ocr_by_image(off, off)
        out = await self.shoot_png(real_png())
        self.assertEqual(out["address_bar_scheme"], "unknown")
        self.service.manager.ocr.extract_from_image.side_effect = RuntimeError("tesseract crashed")
        self.scrubber.screenshot_enabled = False
        out = await self.shoot_png(real_png())
        self.assertEqual(out["address_bar_scheme"], "unknown")
        self.assertTrue(Path(out["screenshot_path"]).exists())

    async def test_an_unredacted_shot_is_checked_from_the_strip_alone(self) -> None:
        url = self.word("https://example.com/one", 600, 140)
        seen = self.ocr_by_image({"available": True, "redaction_blocks": []}, {"available": True, "redaction_blocks": [url]})
        data = real_png()
        out = await self.shoot_png(data, redact=False)
        self.assertEqual((out["redaction"], out["address_bar_scheme"]), ("off_by_request", True))
        self.assertEqual([p.endswith("-strip.png") for p in seen], [True])
        self.assertEqual(Path(out["screenshot_path"]).read_bytes(), data)

    async def test_a_page_not_on_https_has_no_field(self) -> None:
        self.page.url = "http://example.com/one"
        out = await self.shoot_png(real_png())
        self.assertNotIn("address_bar_scheme", out)


class ScrollPatchTests(unittest.IsolatedAsyncioTestCase):
    """The scroll patch's wiring; test_scroll_browser.py runs it against a real Chromium."""

    def test_applied(self) -> None:
        from app.browser.services.actions import BrowserActionService as S

        self.assertEqual(S.scroll.__module__, hlf.__name__)
        self.assertEqual(S._dispatch_decision.__module__, hlf.__name__)

    async def test_dispatch_passes_the_point_and_others_go_upstream(self) -> None:
        from app.browser.services.actions import BrowserActionService
        from app.models import BrowserActionDecision

        manager = MagicMock()
        manager.navigate = AsyncMock(return_value={"ok": "navigate"})
        manager.scroll = AsyncMock(side_effect=AssertionError("upstream manager.scroll drops x/y"))
        service = BrowserActionService(manager)
        service.scroll = AsyncMock(return_value={"ok": "scroll"})
        d = BrowserActionDecision(action="scroll", reason="r", delta_y=800, x=1000, y=600)
        self.assertEqual(await service._dispatch_decision("s1", d, approval_id=None), {"ok": "scroll"})
        service.scroll.assert_awaited_once_with("s1", 0, 800, x=1000, y=600)
        d = BrowserActionDecision(action="navigate", reason="r", url="https://example.com/")
        self.assertEqual(await service._dispatch_decision("s1", d, approval_id=None), {"ok": "navigate"})

    async def test_scroll_records_the_report_in_the_target(self) -> None:
        from app.browser.services.actions import BrowserActionService

        manager = MagicMock()
        page = object()
        manager.get_session = AsyncMock(return_value=SimpleNamespace(page=page))
        manager._settle = AsyncMock()

        async def run_action(session: object, name: str, target: dict, operation: object) -> dict:
            await operation()
            return {"name": name, "target": target}

        manager._run_action = run_action
        seen = {}

        async def fake_scroll_page(pg, dx, dy, x, y, *, settle):
            seen.update(page=pg, args=(dx, dy, x, y))
            await settle()
            return {"moved": True}

        original = hlf.scroll_page
        hlf.scroll_page = fake_scroll_page
        try:
            out = await BrowserActionService(manager).scroll("s1", 0, 800, x=10, y=20)
        finally:
            hlf.scroll_page = original
        self.assertEqual(out["name"], "scroll")
        self.assertEqual(out["target"], {"delta_x": 0, "delta_y": 800, "x": 10, "y": 20, "scroll": {"moved": True}})
        self.assertEqual(seen, {"page": page, "args": (0, 800, 10, 20)})
        manager._settle.assert_awaited_once_with(page)

    def test_verification(self) -> None:
        from app.browser.services.actions import BrowserActionService as S

        same = {"url": "u", "title": "t", "text_excerpt": "x"}
        moved = S.action_verification("scroll", {"scroll": {"moved": True}}, same, same)
        self.assertEqual((moved["verified"], moved["signals"]), (True, [hlf.SCROLL_SIGNAL]))
        still = S.action_verification("scroll", {"scroll": {"moved": False}}, same, same)
        self.assertEqual((still["verified"], still["signals"]), (False, []))
        frame = S.action_verification("scroll", {"scroll": {"moved": None}}, same, same)
        self.assertFalse(frame["verified"])
        # A scroll that also changed the text is verified as upstream verified it.
        text = S.action_verification("scroll", {}, same, {**same, "text_excerpt": "y"})
        self.assertEqual((text["verified"], text["signals"]), (True, ["text_excerpt_changed"]))
        # Other actions are upstream's, whatever the target holds.
        click = S.action_verification("click", {"scroll": {"moved": True}}, same, same)
        self.assertEqual((click["verified"], click["signals"]), (False, []))


# ── a new tab the person opens ──────────────────────────────────────────────


class NtpFrame:
    def __init__(self, url: str, parent: object = None) -> None:
        self.url = url
        self.parent_frame = parent


class NtpPage:
    """A page as diagnostics sees it: its URL follows its top frame's commits."""

    def __init__(self, url: str = "about:blank", opener: object = None) -> None:
        self.url = url
        self._impl_obj = SimpleNamespace(_opener=opener)
        self.main_frame = NtpFrame(url)

    def is_closed(self) -> bool:
        return False


def fake_manager(*pages: object) -> SimpleNamespace:
    """The BrowserManager methods the page guard calls, upstream's own, over a manager of fakes."""
    import types

    from app.browser_manager import BrowserManager

    m = SimpleNamespace(settings=SimpleNamespace(allowed_host_patterns=["*"]))
    for name in ("_assert_url_allowed", "_assert_runtime_url_allowed", "_url_off_list",
                 "_session_has_refused_page", "_open_page_counts"):
        setattr(m, name, types.MethodType(getattr(BrowserManager, name), m))
    m.page_provenance = PageProvenance(url_refused=m._url_off_list)
    m.tabs = SimpleNamespace(pages=lambda session: list(pages))
    return m


def guard(manager: SimpleNamespace) -> object:
    from app.browser.services.diagnostics import BrowserDiagnosticsService

    diag = object.__new__(BrowserDiagnosticsService)
    diag.manager = manager
    diag._birth_judgements = {}
    diag._return_to_blank = AsyncMock()
    return diag


class NewTabTests(unittest.IsolatedAsyncioTestCase):
    def test_the_patch_is_applied(self) -> None:
        from app.browser.services.diagnostics import BrowserDiagnosticsService
        from app.browser_manager import BrowserManager

        self.assertEqual(BrowserManager._assert_runtime_url_allowed.__module__, "happy_live_frames")
        self.assertEqual(BrowserDiagnosticsService._on_frame_navigated.__module__, "happy_live_frames")

    def test_only_the_new_tab_page_of_chrome_is_allowed(self) -> None:
        m = fake_manager()
        for url in ("chrome://newtab/", "chrome://new-tab-page/", "https://example.com/", "about:blank"):
            m._assert_runtime_url_allowed(url)
            self.assertFalse(m._url_off_list(url), url)
        for url in ("chrome://settings/", "chrome://newtab/x", "chrome://newtab/?q=1", "chrome://newtab/#a",
                    "chrome://new-tab-page/foo", "chrome-untrusted://new-tab-page/", "CHROME://NEWTAB/",
                    "chrome://version/", "devtools://devtools/", "file:///etc/passwd", "chrome://newtab.evil/"):
            with self.assertRaises(PermissionError, msg=url):
                m._assert_runtime_url_allowed(url)
            self.assertTrue(m._url_off_list(url), url)
        # The agent's own target URLs are upstream's: http(s) only, the new-tab page included.
        with self.assertRaises(PermissionError):
            m._assert_url_allowed("chrome://newtab/")

    async def commit(self, diag: object, page: NtpPage, url: str, **kw: object) -> None:
        page.url = url
        page.main_frame = NtpFrame(url)
        diag._on_frame_navigated(SimpleNamespace(id="s1"), page, page.main_frame, **kw)
        await asyncio.sleep(0)

    async def test_a_tab_the_person_opens_is_clean(self) -> None:
        own, tab = NtpPage("https://example.com/"), NtpPage()
        m = fake_manager(own, tab)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(tab)  # attach_popup, as the context reported it
        self.assertTrue(m.page_provenance.refused(tab))
        await self.commit(diag, tab, "chrome://newtab/", reported=True)
        self.assertFalse(m.page_provenance.refused(tab))
        self.assertTrue(m.page_provenance.controller_opened(tab))
        diag._return_to_blank.assert_not_called()
        # It does not taint the session's own tab, and what the person types next is judged as usual.
        self.assertFalse(m._session_has_refused_page(SimpleNamespace(id="s1")))
        await self.commit(diag, own, "https://example.com/two")
        await self.commit(diag, tab, "https://example.org/")
        self.assertFalse(m.page_provenance.refused(tab) or m.page_provenance.refused(own))
        diag._return_to_blank.assert_not_called()
        await self.commit(diag, tab, "chrome://settings/")
        self.assertTrue(m.page_provenance.refused(tab))
        diag._return_to_blank.assert_called_once()

    async def test_a_popup_is_still_judged_by_its_opener(self) -> None:
        opener = NtpPage("https://example.com/")
        popup = NtpPage(opener=opener)
        m = fake_manager(opener, popup)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(popup)
        await self.commit(diag, popup, "chrome://newtab/", reported=True)
        self.assertTrue(m.page_provenance.held_for_verdict(popup))
        self.assertFalse(m.page_provenance.controller_opened(popup))

    async def test_no_opener_alone_does_not_clear_the_hold(self) -> None:
        # A window a refused page opened and then closed reaches the controller with no opener.
        window = NtpPage()
        m = fake_manager(window)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(window)
        await self.commit(diag, window, "about:blank", reported=True)
        self.assertTrue(m.page_provenance.held_for_verdict(window))
        await self.commit(diag, window, "https://example.com/")
        self.assertTrue(m.page_provenance.refused(window))
        self.assertFalse(m.page_provenance.controller_opened(window))

    async def test_a_tainted_page_stays_tainted_on_the_new_tab_page(self) -> None:
        page = NtpPage()
        m = fake_manager(page)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(page)
        m.page_provenance.opener_judged(page, opener_refused=True)
        await self.commit(diag, page, "chrome://newtab/")
        self.assertTrue(m.page_provenance.refused(page))
        self.assertFalse(m.page_provenance.controller_opened(page))

    async def test_a_birth_being_judged_is_left_to_its_verdict(self) -> None:
        page = NtpPage()
        m = fake_manager(page)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(page)
        diag._birth_judgements[page] = asyncio.get_running_loop().create_future()
        await self.commit(diag, page, "chrome://newtab/", reported=True)
        self.assertTrue(m.page_provenance.held_for_verdict(page))
        self.assertFalse(m.page_provenance.controller_opened(page))
        diag._birth_judgements[page].cancel()

    async def test_an_iframe_commit_is_not_the_page(self) -> None:
        page = NtpPage()
        m = fake_manager(page)
        diag = guard(m)
        m.page_provenance.opener_lookup_started(page)
        diag._on_frame_navigated(SimpleNamespace(id="s1"), page, NtpFrame("chrome://newtab/", parent=object()))
        self.assertTrue(m.page_provenance.held_for_verdict(page))

    def test_unknown_opener_counts_as_one(self) -> None:
        self.assertTrue(hlf.has_opener(SimpleNamespace()))
        self.assertFalse(hlf.has_opener(NtpPage()))
        self.assertTrue(hlf.has_opener(NtpPage(opener=object())))


class FakeCdp:
    def __init__(self, page: "TabPage") -> None:
        self.page = page
        self.worlds = 0

    async def send(self, method: str, params: dict | None = None) -> dict:
        if method == "Page.getFrameTree":
            return {"frameTree": {"frame": {"id": "F", "loaderId": self.page.loader}}}
        if method == "Page.createIsolatedWorld":
            assert params["worldName"] == hlf.TAB_FOCUS_WORLD
            self.worlds += 1
            return {"executionContextId": self.worlds}
        assert method == "Runtime.evaluate" and params["contextId"] == self.worlds
        assert "isTrusted" in params["expression"]
        return {"result": {"value": self.page.input_at}}


class TabPage:
    def __init__(self, input_at: float = 0) -> None:
        self.input_at, self.loader = input_at, "L1"
        self.cdp = FakeCdp(self)
        self.context = SimpleNamespace(new_cdp_session=AsyncMock(return_value=self.cdp))

    def is_closed(self) -> bool:
        return False


class FollowTabTests(unittest.IsolatedAsyncioTestCase):
    def manager(self, pages: list, current: object, refused: tuple = ()) -> SimpleNamespace:
        session = SimpleNamespace(page=current)

        session.lock = asyncio.Lock()

        def allowed(page: object) -> None:
            if page in refused:
                raise PermissionError("refused")

        m = SimpleNamespace(
            get_session=AsyncMock(return_value=session),
            tabs=SimpleNamespace(pages=lambda s: list(pages)),
            diagnostics=SimpleNamespace(birth_judged=AsyncMock()),
            _page_refused=lambda page: page in refused,
            _assert_page_object_allowed=MagicMock(side_effect=allowed),
            _attach_page_listeners=MagicMock(),
            _persist_session=AsyncMock(),
            session=session,
        )
        m.adopted = []
        real = hlf.adopt_tab

        async def adopt(manager: object, sid: str, target: object) -> int | None:
            index = await real(manager, sid, target)
            m.adopted.append((sid, index))
            return index

        self._real_adopt = real
        hlf.adopt_tab = adopt
        self.addCleanup(setattr, hlf, "adopt_tab", real)
        return m

    async def test_the_tab_last_used_becomes_the_session_page(self) -> None:
        old, new = TabPage(1000), TabPage(2000)
        m = self.manager([old, new], old)
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(m.adopted, [("s1", 1)])
        self.assertIs(m.session.page, new)
        # Once it is the session's page, nothing more happens.
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(len(m.adopted), 1)
        # Input back in the old tab follows it again.
        old.input_at = 3000
        await hlf.follow_active_tab(m, "s1")
        self.assertIs(m.session.page, old)

    async def test_a_tab_the_person_just_opened_is_followed_before_any_input(self) -> None:
        old, new = TabPage(1000), TabPage(0)
        m = self.manager([old, new], old)
        diag = guard(fake_manager(old, new))
        diag.manager.page_provenance.opener_lookup_started(new)
        new.url, new._impl_obj = "chrome://newtab/", SimpleNamespace(_opener=None)
        diag._on_frame_navigated(SimpleNamespace(id="s1"), new, NtpFrame("chrome://newtab/"), reported=True)
        self.assertGreater(getattr(new, hlf._OPENED_ATTR), 1000)
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(m.adopted, [("s1", 1)])

    async def test_the_current_tab_used_last_stays(self) -> None:
        cur, other = TabPage(2000), TabPage(1000)
        m = self.manager([cur, other], cur)
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(m.adopted, [])

    async def test_nothing_used_nothing_followed(self) -> None:
        cur, other = TabPage(0), TabPage(0)
        m = self.manager([cur, other], cur)
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(m.adopted, [])

    async def test_a_refused_tab_is_never_read_nor_followed(self) -> None:
        cur, bad = TabPage(1000), TabPage(5000)
        m = self.manager([cur, bad], cur, refused=(bad,))
        await hlf.follow_active_tab(m, "s1")
        self.assertEqual(m.adopted, [])
        bad.context.new_cdp_session.assert_not_awaited()

    async def test_one_world_per_document(self) -> None:
        page = TabPage(7)
        await hlf._tab_input_at(page)
        await hlf._tab_input_at(page)
        self.assertEqual(page.cdp.worlds, 1)
        page.loader = "L2"
        self.assertEqual(await hlf._tab_input_at(page), 7.0)
        self.assertEqual(page.cdp.worlds, 2)

    async def test_a_single_tab_reads_nothing(self) -> None:
        only = TabPage(1)
        m = self.manager([only], only)
        await hlf.follow_active_tab(m, "s1")
        only.context.new_cdp_session.assert_not_awaited()

    async def test_adopting_checks_like_activate_and_never_brings_to_front(self) -> None:
        cur, other = TabPage(0), TabPage(0)
        other.bring_to_front = AsyncMock()
        m = self.manager([cur, other], cur)
        self.assertEqual(await self._real_adopt(m, "s1", other), 1)
        self.assertIs(m.session.page, other)
        m.diagnostics.birth_judged.assert_awaited_once_with(other)
        m._assert_page_object_allowed.assert_called_once_with(other)
        m._persist_session.assert_awaited_once()
        other.bring_to_front.assert_not_awaited()
        m2 = self.manager([cur, other], cur, refused=(other,))
        with self.assertRaises(PermissionError):
            await self._real_adopt(m2, "s1", other)
        self.assertIs(m2.session.page, cur)
        m3 = self.manager([cur], cur)
        self.assertIsNone(await self._real_adopt(m3, "s1", other))

    def test_front_tab(self) -> None:
        a, b, c = object(), object(), object()
        self.assertIs(hlf.front_tab(a, [(a, 1.0), (b, 3.0), (c, 2.0)]), b)
        self.assertIsNone(hlf.front_tab(a, [(a, 3.0), (b, 2.0)]))
        self.assertIsNone(hlf.front_tab(a, [(a, None), (b, None)]))
        self.assertIs(hlf.front_tab(a, [(a, None), (b, 2.0)]), b)


if __name__ == "__main__":
    unittest.main()


class DownloadDeleteTests(unittest.TestCase):
    """DELETE /happy/sessions/{id}/downloads/{download_id}?sha256= (a download saved to the vault)."""

    TOKEN = "download-delete-test-token-0123456789"

    def setUp(self) -> None:
        import hashlib
        import json

        from fastapi import FastAPI
        from fastapi.testclient import TestClient

        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.art = self.root / "s1"
        (self.art / "downloads").mkdir(parents=True)
        self.data = b"%PDF-1.7 statement bytes\n"
        self.sha = hashlib.sha256(self.data).hexdigest()
        self.file = self.art / "downloads" / "statement.pdf"
        self.file.write_bytes(self.data)
        self.record = {"id": "a1b2c3d4e5f6", "status": "completed", "filename": "statement.pdf",
                       "path": str(self.file), "url": "/artifacts/s1/downloads/statement.pdf", "source_url": "https://bank.test/x?t=1"}
        other = {"id": "0f0f0f0f0f0f", "status": "completed", "filename": "keep.txt", "path": str(self.art / "downloads" / "keep.txt")}
        (self.art / "downloads" / "keep.txt").write_text("keep")
        (self.art / "downloads.jsonl").write_text(json.dumps(other) + "\n" + json.dumps(self.record) + "\n")
        self.session = SimpleNamespace(id="s1", artifact_dir=self.art, downloads=[other, dict(self.record)])
        sessions = {"s1": self.session}

        async def get_session(sid: str) -> object:
            if sid not in sessions:
                raise KeyError(sid)
            return sessions[sid]

        self.manager = SimpleNamespace(
            settings=SimpleNamespace(artifact_root=str(self.root), api_bearer_token=self.TOKEN, api_bearer_tokens=""),
            sessions=sessions,
            get_session=get_session,
            _persist_session=AsyncMock(),
            audit=SimpleNamespace(append=AsyncMock()),
        )
        application = FastAPI()
        hlf.install_download_routes(application, self.manager)
        self.client = TestClient(application)

    def delete(self, download_id: str = "a1b2c3d4e5f6", sha: str | None = None, token: str | None = TOKEN, sid: str = "s1"):
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        return self.client.delete(f"/happy/sessions/{sid}/downloads/{download_id}", params={"sha256": sha or self.sha}, headers=headers)

    def test_deletes_the_file_the_record_and_its_jsonl_line(self) -> None:
        r = self.delete()
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json(), {"deleted": True, "download_id": "a1b2c3d4e5f6", "sha256": self.sha, "size": len(self.data)})
        self.assertFalse(self.file.exists())
        self.assertTrue((self.art / "downloads" / "keep.txt").exists())
        self.assertEqual([d["id"] for d in self.session.downloads], ["0f0f0f0f0f0f"])
        jsonl = (self.art / "downloads.jsonl").read_text()
        self.assertNotIn("a1b2c3d4e5f6", jsonl)
        self.assertIn("0f0f0f0f0f0f", jsonl)
        self.manager._persist_session.assert_awaited_once()
        ev = self.manager.audit.append.await_args.kwargs
        self.assertEqual(ev["event_type"], "download_deleted")
        self.assertEqual(ev["details"]["download_id"], "a1b2c3d4e5f6")
        # Neither the file's name nor its source reaches the answer or the audit.
        for text in (r.text, repr(ev)):
            self.assertNotIn("statement", text)
            self.assertNotIn("bank.test", text)
        self.assertEqual(self.delete().status_code, 404)

    def test_a_token_is_required(self) -> None:
        self.assertEqual(self.delete(token=None).status_code, 401)
        self.assertEqual(self.delete(token="wrong-token-wrong-token-wrong").status_code, 401)
        self.assertTrue(self.file.exists())

    def test_a_hash_mismatch_keeps_everything(self) -> None:
        r = self.delete(sha="0" * 64)
        self.assertEqual((r.status_code, r.json()["code"]), (409, "hash_mismatch"))
        self.assertTrue(self.file.exists())
        self.assertEqual(len(self.session.downloads), 2)
        self.assertIn("a1b2c3d4e5f6", (self.art / "downloads.jsonl").read_text())
        self.manager.audit.append.assert_not_awaited()

    def test_a_path_outside_the_downloads_directory_is_refused(self) -> None:
        outside = self.root / "secret.txt"
        outside.write_bytes(self.data)
        self.session.downloads[1]["path"] = str(self.art / "downloads" / ".." / ".." / "secret.txt")
        r = self.delete()
        self.assertEqual((r.status_code, r.json()["code"]), (403, "outside"))
        self.assertTrue(outside.exists())
        link = self.art / "downloads" / "link.pdf"
        link.symlink_to(outside)
        self.session.downloads[1]["path"] = str(link)
        r = self.delete()
        self.assertEqual((r.status_code, r.json()["code"]), (403, "outside"))
        self.assertTrue(outside.exists() and link.is_symlink())

    def test_unknown_session_id_or_bad_input(self) -> None:
        self.assertEqual(self.delete(sid="s2").status_code, 404)
        self.assertEqual(self.delete(download_id="ffffffffffff").status_code, 404)
        self.assertEqual(self.delete(download_id="nothex!").status_code, 400)
        self.assertEqual(self.delete(sha="xyz").status_code, 400)
        self.session.downloads[1]["status"] = "failed"
        self.assertEqual(self.delete().status_code, 404)
        self.assertTrue(self.file.exists())

    def test_a_session_that_is_not_live_is_refused(self) -> None:
        del self.manager.sessions["s1"]
        self.assertEqual(self.delete().status_code, 404)
        self.assertTrue(self.file.exists())


class UploadStageTests(unittest.TestCase):
    """POST /happy/sessions/{id}/uploads?name=&sha256= (browser_stage_upload)."""

    TOKEN = "upload-stage-test-token-0123456789ab"

    def setUp(self) -> None:
        import hashlib

        from fastapi import FastAPI
        from fastapi.testclient import TestClient

        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.uploads = self.root / "uploads"
        self.dir = self.uploads / "s1"
        self.dir.mkdir(parents=True)
        self.data = b"\x89PNG\r\n\x1a\n staged bytes"
        self.sha = hashlib.sha256(self.data).hexdigest()
        self.session = SimpleNamespace(id="s1", upload_dir=self.dir)
        sessions = {"s1": self.session}

        async def get_session(sid: str) -> object:
            if sid not in sessions:
                raise KeyError(sid)
            return sessions[sid]

        self.manager = SimpleNamespace(
            settings=SimpleNamespace(upload_root=str(self.uploads), api_bearer_token=self.TOKEN, api_bearer_tokens=""),
            sessions=sessions,
            get_session=get_session,
            audit=SimpleNamespace(append=AsyncMock()),
        )
        application = FastAPI()
        hlf.install_upload_routes(application, self.manager)
        self.client = TestClient(application)

    def post(self, name: str = "shot.png", data: bytes | None = None, sha: str | None = None, token: str | None = TOKEN, sid: str = "s1"):
        headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/octet-stream"} if token else {}
        return self.client.post(
            f"/happy/sessions/{sid}/uploads", params={"name": name, "sha256": sha or self.sha},
            content=self.data if data is None else data, headers=headers,
        )

    def test_writes_a_new_file_in_the_sessions_own_dir_and_audits_it(self) -> None:
        r = self.post()
        self.assertEqual(r.status_code, 200, r.text)
        out = r.json()
        self.assertEqual(out, {"file_path": str(self.dir.resolve() / "shot.png"), "name": "shot.png", "size": len(self.data), "sha256": self.sha})
        self.assertEqual((self.dir / "shot.png").read_bytes(), self.data)
        self.assertEqual(os.stat(self.dir / "shot.png").st_mode & 0o777, 0o660)
        ev = self.manager.audit.append.await_args.kwargs
        self.assertEqual((ev["event_type"], ev["session_id"]), ("upload_staged", "s1"))
        self.assertEqual(ev["details"], {"name": "shot.png", "size": len(self.data), "sha256": self.sha})
        self.assertNotIn("staged bytes", repr(ev))
        # The same name again: a new file beside it, the first kept.
        again = self.post().json()
        self.assertEqual(again["name"], "shot-1.png")
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["shot-1.png", "shot.png"])

    def test_a_token_is_required(self) -> None:
        self.assertEqual(self.post(token=None).status_code, 401)
        self.assertEqual(self.post(token="wrong-token-wrong-token-wrong").status_code, 401)
        self.assertEqual(list(self.dir.iterdir()), [])

    def test_a_bad_basename_is_refused(self) -> None:
        for name in ("", ".env", "../x.png", "a/b.png", "x y.png", "..", "a" * 129, "é.png"):
            r = self.post(name=name)
            self.assertEqual((r.status_code, r.json()["code"]), (400, "bad_name"), name)
        self.assertEqual(self.post(sha="xyz").status_code, 400)
        self.assertEqual(list(self.dir.iterdir()), [])
        self.assertEqual(list(self.uploads.iterdir()), [self.dir])

    def test_a_dead_session_is_refused(self) -> None:
        self.assertEqual(self.post(sid="s2").status_code, 404)
        del self.manager.sessions["s1"]
        self.assertEqual(self.post().status_code, 404)
        self.assertEqual(list(self.dir.iterdir()), [])

    def test_a_hash_mismatch_keeps_nothing(self) -> None:
        r = self.post(sha="0" * 64)
        self.assertEqual((r.status_code, r.json()["code"]), (409, "hash_mismatch"))
        self.assertEqual(list(self.dir.iterdir()), [])
        self.manager.audit.append.assert_not_awaited()

    def test_too_large_keeps_nothing(self) -> None:
        old = hlf.UPLOAD_MAX_BYTES
        hlf.UPLOAD_MAX_BYTES = 8
        self.addCleanup(setattr, hlf, "UPLOAD_MAX_BYTES", old)
        r = self.post()
        self.assertEqual((r.status_code, r.json()["code"]), (413, "too_large"))

        async def chunks():
            yield b"12345"
            yield b"67890"

        with self.assertRaises(hlf.UploadRefused) as cm:
            asyncio.run(hlf.stage_upload(self.manager, "s1", "big.bin", self.sha, chunks()))
        self.assertEqual(cm.exception.code, "too_large")
        self.assertEqual(list(self.dir.iterdir()), [])

    def test_a_symlink_in_the_target_is_never_followed(self) -> None:
        outside = self.root / "outside.png"
        outside.write_bytes(b"keep")
        (self.dir / "shot.png").symlink_to(outside)
        r = self.post()
        self.assertEqual(r.status_code, 200, r.text)
        self.assertEqual(r.json()["name"], "shot-1.png")
        self.assertEqual(outside.read_bytes(), b"keep")
        self.assertTrue((self.dir / "shot.png").is_symlink())

    def test_an_upload_dir_that_is_a_symlink_or_outside_is_refused(self) -> None:
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()
        link = self.uploads / "s1-link"
        link.symlink_to(elsewhere)
        self.session.upload_dir = link
        r = self.post()
        self.assertEqual((r.status_code, r.json()["code"]), (403, "outside"))
        self.session.upload_dir = elsewhere
        r = self.post()
        self.assertEqual((r.status_code, r.json()["code"]), (403, "outside"))
        self.session.upload_dir = self.uploads
        self.assertEqual(self.post().status_code, 403)
        self.assertEqual(list(elsewhere.iterdir()), [])


def parse_acl(raw: bytes) -> list[tuple[int, int, int]]:
    import struct as st

    assert st.unpack_from("<I", raw)[0] == 2
    return [st.unpack_from("<HHI", raw, 4 + 8 * i) for i in range((len(raw) - 4) // 8)]


class SessionDirShareTests(unittest.TestCase):
    """Each session's artifacts/<sid> is traverse-only for the host agent, its downloads full use."""

    AGENT = 4242

    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        patcher = mock.patch.dict(os.environ, {hlf.HOST_AGENT_ENV: str(self.AGENT)})
        patcher.start()
        self.addCleanup(patcher.stop)
        os.chmod(self.root, 0o770)

    def test_the_patch_is_applied(self) -> None:
        from app import artifacts

        self.assertTrue(hasattr(artifacts.SessionArtifactService.prepare_session_dir, "_happy_upstream"))

    def test_xattr_layout(self) -> None:
        raw = hlf.acl_xattr(7, {9: 1, 3: 7}, 5, 7, 0)
        self.assertEqual(parse_acl(raw), [(1, 7, 0xFFFFFFFF), (2, 7, 3), (2, 1, 9), (4, 5, 0xFFFFFFFF), (0x10, 7, 0xFFFFFFFF), (0x20, 0, 0xFFFFFFFF)])

    def test_prepare_names_the_host_agent(self) -> None:
        from app.artifacts import SessionArtifactService

        old = os.umask(0o007)
        try:
            art = SessionArtifactService(self.root).prepare_session_dir("s1")
            (art / "downloads" / "f.pdf").write_bytes(b"%PDF")
            (art / "shot.png").write_bytes(b"png")
        finally:
            os.umask(old)
        users = lambda p, name="system.posix_acl_access": {e[2]: e[1] for e in parse_acl(os.getxattr(p, name)) if e[0] == 2}
        self.assertEqual(users(art), {self.AGENT: 1}, "traverse only on artifacts/<sid>")
        with self.assertRaises(OSError):
            os.getxattr(art, "system.posix_acl_default")
        self.assertEqual(users(art / "downloads")[self.AGENT], 7)
        self.assertEqual(users(art / "downloads", "system.posix_acl_default"), {self.AGENT: 7, os.getuid(): 7})
        other = [e for e in parse_acl(os.getxattr(art / "downloads", "system.posix_acl_default")) if e[0] == 0x20]
        self.assertEqual(other, [(0x20, 0, 0xFFFFFFFF)])
        # A saved download inherits the entry; the screenshot beside it gets none.
        self.assertEqual(users(art / "downloads" / "f.pdf")[self.AGENT], 7)
        with self.assertRaises(OSError):
            os.getxattr(art / "shot.png", "system.posix_acl_access")
        self.assertEqual(os.stat(art / "shot.png").st_mode & 0o007, 0)

    def test_no_agent_names_nobody(self) -> None:
        from app.artifacts import SessionArtifactService

        for value in ("", "0", "abc", str(os.getuid())):
            with mock.patch.dict(os.environ, {hlf.HOST_AGENT_ENV: value}):
                art = SessionArtifactService(self.root).prepare_session_dir(f"n{value or 'x'}")
                with self.assertRaises(OSError):
                    os.getxattr(art, "system.posix_acl_access")

    def test_a_symlinked_dir_is_left_alone(self) -> None:
        target = self.root / "elsewhere"
        target.mkdir()
        (self.root / "s2").symlink_to(target)
        hlf.share_session_dir(self.root / "s2")
        with self.assertRaises(OSError):
            os.getxattr(target, "system.posix_acl_access")


class DownloadShareTests(unittest.IsolatedAsyncioTestCase):
    """A completed download keeps group read/write, so the host agent's ACL entry applies."""

    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.art = self.root / "s1"
        (self.art / "downloads").mkdir(parents=True)
        self.session = SimpleNamespace(id="s1", artifact_dir=self.art, downloads=[])

    def test_the_patch_is_applied(self) -> None:
        from app import downloads

        self.assertTrue(hasattr(downloads.DownloadCaptureService.capture, "_happy_upstream"))

    def test_a_0600_download_gets_group_read_write(self) -> None:
        f = self.art / "downloads" / "report.csv"
        f.write_text("a,b\n")
        os.chmod(f, 0o600)
        hlf.share_download({"status": "completed", "path": str(f), "id": "x"}, self.session)
        self.assertEqual(os.stat(f).st_mode & 0o777, 0o660)

    def test_nothing_else_is_touched(self) -> None:
        outside = self.root / "outside.txt"
        outside.write_text("x")
        os.chmod(outside, 0o600)
        link = self.art / "downloads" / "link.txt"
        link.symlink_to(outside)
        failed = self.art / "downloads" / "failed.bin"
        failed.write_text("x")
        os.chmod(failed, 0o600)
        for rec in ({"status": "completed", "path": str(outside)}, {"status": "completed", "path": str(link)},
                    {"status": "failed", "path": str(failed)}, {"status": "blocked", "path": None}):
            hlf.share_download(rec, self.session)
        self.assertEqual(os.stat(outside).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(failed).st_mode & 0o777, 0o600)

    async def test_capture_shares_what_it_saved(self) -> None:
        from app.downloads import DownloadCaptureService

        class Download:
            suggested_filename = "statement.pdf"
            url = "https://bank.test/x"

            async def save_as(self, path: str) -> None:
                Path(path).write_bytes(b"pdf")
                os.chmod(path, 0o600)

            async def failure(self) -> None:
                return None

        svc = DownloadCaptureService(SimpleNamespace(append_jsonl=AsyncMock()))
        record = await svc.capture(self.session, Download())
        self.assertEqual(record["status"], "completed")
        self.assertEqual(os.stat(record["path"]).st_mode & 0o777, 0o660)


class RestartTests(unittest.TestCase):
    """GET /happy/busy and POST /happy/sessions/restore (see "a graceful pod restart")."""

    def setUp(self) -> None:
        from fastapi import FastAPI
        from fastapi.testclient import TestClient

        from app.browser.services import session_creation

        self.sc = session_creation
        self.inner = FastAPI()
        self.manager = SimpleNamespace(sessions={})

        async def create_session(**kw: object) -> dict:
            # What upstream's create() does with the id: asks the module for it, by name, then.
            sid = session_creation.new_session_id()
            self.manager.sessions[sid] = kw
            return {"id": sid, "status": "active", "takeover_url": "http://x/?password=secret"}

        self.manager.create_session = AsyncMock(side_effect=create_session)
        self.counter = hlf.InflightCounter(self.inner)
        hlf.install_restart_routes(self.inner, self.manager, self.counter)
        self.client = TestClient(self.counter)

    def test_busy_counts_work_only(self) -> None:
        self.assertEqual(self.client.get("/happy/busy").json(), {"inflight": 0})
        counts = hlf.InflightCounter.counts
        for path, method in [("/readyz", "GET"), ("/healthz", "GET"), ("/happy/busy", "GET"), ("/share/abc/frame", "GET"),
                             ("/happy/sessions/abc/focus", "GET"), ("/mcp", "GET")]:
            self.assertFalse(counts({"path": path, "method": method}), path)
        for path, method in [("/mcp", "POST"), ("/sessions/abc/observe", "GET"), ("/sessions", "POST"),
                             ("/happy/sessions/abc/screen/front", "POST")]:
            self.assertTrue(counts({"path": path, "method": method}), path)

    def test_busy_sees_a_request_in_progress(self) -> None:
        seen: list = []

        async def slow() -> dict:
            seen.append(self.client.app.inflight)
            return {}

        self.inner.add_api_route("/work", slow, methods=["POST"])
        self.client.post("/work")
        self.assertEqual(seen, [1])
        self.assertEqual(self.counter.inflight, 0)

    def test_restore_keeps_the_id(self) -> None:
        r = self.client.post("/happy/sessions/restore", json={"session_id": "0123456789ab", "start_url": "https://example.com/", "auth_profile": "happy-chat"})
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json(), {"id": "0123456789ab", "status": "active"})
        self.assertEqual(self.manager.sessions["0123456789ab"], {"start_url": "https://example.com/", "auth_profile": "happy-chat"})
        # Any other create gets a fresh id again.
        fresh = self.sc.new_session_id()
        self.assertTrue(self.sc.is_session_id(fresh))
        self.assertNotEqual(fresh, "0123456789ab")

    def test_restore_refuses(self) -> None:
        for body in [{"session_id": "nope"}, {"session_id": "0123456789AB"}, {}, {"session_id": "0123456789ab", "x": 1},
                     {"session_id": "0123456789ab", "start_url": 3}, [1]]:
            r = self.client.post("/happy/sessions/restore", json=body)
            self.assertEqual((r.status_code, r.json()["code"]), (400, "bad_request"), body)
        self.manager.sessions["0123456789ab"] = {}
        r = self.client.post("/happy/sessions/restore", json={"session_id": "0123456789ab"})
        self.assertEqual((r.status_code, r.json()["code"]), (409, "session_live"))
        self.manager.create_session.assert_not_called()

    def test_install_restore_once(self) -> None:
        patched = self.sc.new_session_id
        hlf.install_restore(self.sc)
        self.assertIs(self.sc.new_session_id, patched)
