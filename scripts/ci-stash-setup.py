#!/usr/bin/env python3
"""Configure a disposable local Stash and load the UI-test library.

Credentials come from the environment. The generated API key is checked and
then discarded. It is never printed.
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def redact(text):
    secret = os.environ.get("STASH_UI_PASSWORD", "")
    if secret:
        text = text.replace(secret, "[redacted]")
    return text


def fail(message):
    print(redact(message), file=sys.stderr)
    raise SystemExit(1)


class Server:
    def __init__(self, base):
        self.base = base.rstrip("/")
        host = urllib.parse.urlparse(self.base).hostname
        if host not in ("127.0.0.1", "localhost"):
            fail("refusing a non-local Stash URL")
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor())

    def graphql(self, query, variables=None):
        payload = json.dumps({"query": query, "variables": variables or {}}).encode()
        request = urllib.request.Request(
            self.base + "/graphql",
            data=payload,
            headers={"Content-Type": "application/json"},
        )
        try:
            with self.opener.open(request, timeout=120) as response:
                body = json.load(response)
        except urllib.error.HTTPError as error:
            detail = error.read().decode("utf-8", "replace")
            fail(f"graphql HTTP {error.code}: {detail[:500]}")
        if body.get("errors"):
            messages = "; ".join(item.get("message", "error") for item in body["errors"])
            fail(f"graphql: {messages}")
        return body["data"]

    def login(self, username, password):
        payload = urllib.parse.urlencode({"username": username, "password": password}).encode()
        request = urllib.request.Request(self.base + "/login", data=payload)
        try:
            with self.opener.open(request, timeout=30) as response:
                status = response.status
        except urllib.error.HTTPError as error:
            fail(f"login HTTP {error.code}")
        if status != 200:
            fail(f"login status {status}")


def wait_for_scenes(server):
    deadline = time.time() + 180
    last = "scan has not finished"
    while time.time() < deadline:
        jobs = server.graphql("query { jobQueue { id status error description } }")["jobQueue"] or []
        failed = [job for job in jobs if job["status"] == "FAILED"]
        if failed:
            fail("scan failed: " + "; ".join(job.get("error") or job.get("description") or "failed" for job in failed))
        busy = [job for job in jobs if job["status"] in ("READY", "RUNNING", "STOPPING")]
        found = server.graphql(
            """
            query {
              findScenes(filter: { per_page: 20 }) {
                count
                scenes { id files { path format video_codec audio_codec } }
              }
            }
            """
        )["findScenes"]
        if not busy and found["count"] >= 3:
            return found["scenes"]
        last = f"{found['count']} scenes, {len(busy)} jobs still running"
        time.sleep(0.5)
    fail(last)


def main():
    base = os.environ.get("STASH_UI_URL", "")
    username = os.environ.get("STASH_UI_USER", "")
    password = os.environ.get("STASH_UI_PASSWORD", "")
    if not base or not username or not password:
        fail("STASH_UI_URL, STASH_UI_USER, and STASH_UI_PASSWORD are required")
    server = Server(base)
    server.graphql(
        """
        mutation($input: ConfigGeneralInput!) {
          configureGeneral(input: $input) { username }
        }
        """,
        {"input": {"username": username, "password": password}},
    )
    print("test username configured")
    server.login(username, password)
    print("password login succeeded")
    generated = server.graphql("mutation { generateAPIKey(input: {}) }")["generateAPIKey"]
    if not isinstance(generated, str) or len(generated) < 8:
        fail("API key was not generated")
    print(f"api key generated ({len(generated)} characters)")
    del generated
    server.graphql(
        """
        mutation($input: ScanMetadataInput!) { metadataScan(input: $input) }
        """,
        {
            "input": {
                "scanGenerateCovers": True,
                "scanGeneratePreviews": False,
                "scanGenerateImagePreviews": False,
                "scanGenerateSprites": False,
                "scanGeneratePhashes": False,
                "scanGenerateThumbnails": False,
                "scanGenerateClipPreviews": False,
            }
        },
    )
    scenes = wait_for_scenes(server)
    by_name = {}
    for scene in scenes:
        path = ((scene.get("files") or [{}])[0].get("path") or "").lower()
        if path.endswith("h264.mp4"):
            by_name["h264"] = scene
        elif path.endswith("hevc.mp4"):
            by_name["hevc"] = scene
        elif path.endswith("h264.mkv"):
            by_name["mkv"] = scene
    if set(by_name) != {"h264", "hevc", "mkv"}:
        fail("scan did not produce the three test videos")
    for name, scene in by_name.items():
        media = scene["files"][0]
        print(
            f"{name} format={media.get('format')} video={media.get('video_codec')} audio={media.get('audio_codec')}"
        )
    performer = server.graphql(
        'mutation { performerCreate(input: { name: "UI Test Performer" }) { id } }'
    )["performerCreate"]["id"]
    tag = server.graphql(
        'mutation { tagCreate(input: { name: "UI Test Tag" }) { id } }'
    )["tagCreate"]["id"]
    studio = server.graphql(
        'mutation { studioCreate(input: { name: "UI Test Studio" }) { id } }'
    )["studioCreate"]["id"]
    updates = {
        "h264": ("uitest-h264", "2026-12-01"),
        "hevc": ("uitest-hevc", "2026-11-01"),
        "mkv": ("uitest-mkv", "2026-10-01"),
    }
    for name, (title, day) in updates.items():
        fields = {"id": by_name[name]["id"], "title": title, "date": day}
        if name == "h264":
            fields["performer_ids"] = [performer]
            fields["tag_ids"] = [tag]
            fields["studio_id"] = studio
        server.graphql(
            """
            mutation($input: SceneUpdateInput!) { sceneUpdate(input: $input) { id } }
            """,
            {"input": fields},
        )
    saved = server.graphql(
        """
        mutation($id: ID!) { sceneSaveActivity(id: $id, resume_time: 15) }
        """,
        {"id": by_name["h264"]["id"]},
    )["sceneSaveActivity"]
    if saved is not True:
        fail("resume time was not saved")
    server.graphql(
        """
        mutation($input: SceneMarkerCreateInput!) { sceneMarkerCreate(input: $input) { id } }
        """,
        {
            "input": {
                "title": "UI Test Marker",
                "seconds": 20,
                "scene_id": by_name["h264"]["id"],
                "primary_tag_id": tag,
            }
        },
    )
    print("library ready: 3 scenes, performer, tag, studio, marker")


if __name__ == "__main__":
    main()
