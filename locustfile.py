import os
from locust import HttpUser, task, between

ADMIN_TOKEN = os.getenv("ADMIN_TOKEN", "fffcdf")


class TutorStudentUser(HttpUser):
    wait_time = between(3, 5)
    _counter = 0

    def on_start(self):
        TutorStudentUser._counter += 1
        idx = ((TutorStudentUser._counter - 1) % 20) + 1
        self.student_id = 800000000 + idx

    def _send_button(self, text: str, name: str):
        payload = {
            "update_id": self.student_id,
            "message": {
                "from": {"id": self.student_id},
                "chat": {"id": self.student_id},
                "text": text,
            },
        }
        with self.client.post(
            "/webhook/load-test",
            json=payload,
            name=name,
            timeout=15,
            catch_response=True,
        ) as resp:
            if resp.status_code >= 500:
                resp.failure(f"HTTP {resp.status_code}: {resp.text[:150]}")
            elif resp.status_code != 200:
                resp.failure(f"Unexpected HTTP {resp.status_code}: {resp.text[:150]}")
            else:
                try:
                    data = resp.json()
                    if data.get("status") != "ok":
                        resp.failure(f"Unexpected body: {data}")
                except Exception as exc:
                    resp.failure(f"Invalid JSON: {exc}")

    @task(4)
    def check_schedule(self):
        self._send_button("Расписание", "SQL: Расписание")

    @task(3)
    def check_deadline(self):
        self._send_button("Дедлайн", "SQL: Дедлайн")

    @task(3)
    def check_assignments(self):
        self._send_button("Задания", "SQL: Задания и оценки")

    @task(3)
    def check_attendance(self):
        self._send_button("Посещаемость", "SQL: Посещаемость")

    @task(1)
    def admin_stats(self):
        with self.client.get(
            "/webhook/admin/stats",
            headers={"X-Admin-Token": ADMIN_TOKEN},
            name="Admin: GET /admin/stats",
            timeout=10,
            catch_response=True,
        ) as resp:
            if resp.status_code != 200:
                resp.failure(f"Admin HTTP {resp.status_code}")