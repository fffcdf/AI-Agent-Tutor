CREATE TABLE students (
    student_id BIGINT UNIQUE,
    phone_number VARCHAR(12) PRIMARY KEY,
    id_of_group SMALLINT,
    limits SMALLINT DEFAULT 0
);

CREATE TABLE logs (
    id BIGSERIAL PRIMARY KEY,
    question TEXT NOT NULL,
    answer TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE schedules (
    id_of_lesson SMALLINT PRIMARY KEY,
    id_of_group SMALLINT,
    topic VARCHAR(100),
    start_date DATE,
    duration SMALLINT,
    lecturer VARCHAR(30),
    link VARCHAR(100)
);

CREATE TABLE assignments (
    id_of_student BIGINT NOT NULL,
    id_of_task SMALLINT NOT NULL,
    name VARCHAR(70),
    description TEXT,
    status VARCHAR(20),
    grade SMALLINT,
    PRIMARY KEY (id_of_task, id_of_student)
);



CREATE TABLE deadlines (
    id_of_task SMALLINT PRIMARY KEY,
    deadline DATE
);

CREATE TABLE attendance (
    id BIGINT PRIMARY KEY,
    id_of_lesson SMALLINT NOT NULL,
    student_id BIGINT,
    was BOOLEAN
);

CREATE INDEX IF NOT EXISTS idx_schedules_group ON public.schedules (id_of_group);
CREATE INDEX IF NOT EXISTS idx_attendance_student ON public.attendance (student_id);
CREATE INDEX IF NOT EXISTS idx_assignments_student ON public.assignments (id_of_student);
CREATE INDEX IF NOT EXISTS idx_logs_created_at ON public.logs (created_at);

INSERT INTO students (student_id, phone_number, id_of_group)
VALUES (NULL,'+79111111111', 12);

INSERT INTO deadlines (id_of_task, deadline)
VALUES (101, '2025-12-25');

INSERT INTO attendance (id, id_of_lesson, student_id, was)
VALUES (932193192,3, 1111111111, true);

INSERT INTO assignments (id_of_task, id_of_student, name, description, status, grade)
VALUES (101, 1111111111, 'ЛР по SQL', 'Написать CREATE TABLE и INSERT', 'проверено', 5);

INSERT INTO schedules (id_of_lesson, id_of_group, topic, start_date, duration, lecturer, link)
VALUES (3, 12, 'Работа с PostgreSQL', '2025-12-19', 90, 'Иванов А.Б.', 'https://zoom.us/j/1234567890');

-- Роли
CREATE USER tutor_readonly WITH PASSWORD 'tutor_readonly_pass';
GRANT CONNECT ON DATABASE n8n TO tutor_readonly;
GRANT USAGE ON SCHEMA public TO tutor_readonly;
GRANT SELECT ON TABLE
    public.students,
    public.schedules,
    public.assignments,
    public.deadlines,
    public.attendance,
    public.logs
TO tutor_readonly;


CREATE USER tutor_writer WITH PASSWORD 'tutor_writer_pass';
GRANT CONNECT ON DATABASE n8n TO tutor_writer;
GRANT SELECT, INSERT ON TABLE public.logs TO tutor_writer;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO tutor_writer;

GRANT SELECT ON TABLE public.students TO tutor_writer;
GRANT UPDATE (student_id, limits) ON TABLE public.students TO tutor_writer;


CREATE USER tutor_memory WITH PASSWORD 'tutor_memory_pass';
GRANT CONNECT ON DATABASE n8n TO tutor_memory;

CREATE SCHEMA IF NOT EXISTS chat_memory AUTHORIZATION tutor_memory;
ALTER ROLE tutor_memory SET search_path TO chat_memory;