# AI-агент-тьютор для студентов IT-курсов (Telegram + n8n + RAG)

Интеллектуальный Telegram-бот для круглосуточной поддержки студентов онлайн-курсов. Система объединяет детерминированный доступ к персональным учебным данным из PostgreSQL, поиск по материалам курса (RAG на Qdrant + Ollama `bge-m3`) и LLM-тьютора с защитой от списывания. Разворачивается локально одной командой через Docker Compose в отказоустойчивом режиме **n8n Queue Mode** (main + 2 workers + Redis).

---

## Ключевые возможности

* **3-контурная маршрутизация запросов (`Switch`):**
  * **Прямой SQL-контур (0 вызовов LLM):** кнопки *«Расписание»*, *«Дедлайны»*, *«Задания»* и *«Посещаемость»* обращаются напрямую к PostgreSQL через read-only роль - ответ приходит за `~68 мс` без расхода токенов и риска галлюцинаций.
  * **Прямой RAG-контур:** кнопка *«Вопрос по материалам курса»* переводит диалог в состояние ожидания вопроса через Redis, ищет релевантные фрагменты лекций в Qdrant (`Ollama bge-m3`, опционально `Cohere Rerank`) и генерирует ответ строго по конспектам.
  * **Fallback AI-агент:** свободные вопросы и разбор ошибок в домашних работах. Системный промпт удерживает роль тьютора - даёт наводящие подсказки вместо готового решения и устойчив к prompt injection.
* **Авторизация и изоляция данных:** первичная привязка Telegram `student_id` по номеру телефона из таблицы `students`. В SQL-запросы идентификатор студента подставляется строго из `Telegram Trigger` на уровне нод n8n - LLM не может подменить чужой ID.
* **Rate Limiting в Redis:** лимит `20 запросов/сутки` на студента по ключу `quota:<student_id>:<YYYY-MM-DD>` с автоматическим TTL.
* **Безопасность БД (RBAC):** разделение прав на три роли PostgreSQL (`tutor_readonly`, `tutor_writer`, `tutor_memory`) вместо доступа от суперпользователя.
* **Анонимизированное логирование:** все диалоги сохраняются в таблицу `logs` без привязки к персональным данным студента.
* **Веб-форма пополнения базы знаний:** загрузка новых конспектов и PDF/MD-материалов курса напрямую в Qdrant через встроенную форму n8n.
* **Admin REST API:** защищённые токеном (`X-Admin-Token`) эндпоинты для статистики, выгрузки логов в CSV, сброса лимитов и healthcheck.

---

## Технологический стек

| Компонент | Технологии |
| :--- | :--- |
| **Оркестрация** | n8n (self-hosted, Queue Mode: `n8n-main` + 2 `n8n-worker`) |
| **Хранение данных** | PostgreSQL 17 (`pgvector`), B-tree индексы, RBAC |
| **Очереди, лимиты, FSM** | Redis 7 (BullMQ + суточные квоты + состояние RAG-диалога) |
| **Векторный поиск (RAG)** | Qdrant, Ollama (`bge-m3`), опционально Cohere Rerank |
| **LLM** | OpenRouter API (гибкая смена моделей) |
| **Интерфейс** | Telegram Bot API (Webhook + постоянная ReplyKeyboard) |
| **Инфраструктура и тесты** | Docker, Docker Compose, Locust |

---

## Архитектура и поток обработки (Workflow)

```mermaid
flowchart TD
    Start(["Telegram Trigger - Входящее сообщение"]) --> R_Get[("Redis - Чтение квоты quota")]

    subgraph RateLimit ["1. Контроль суточного лимита"]
        R_Get --> GW_Limit{"Лимит 20 и более?"}
        GW_Limit -->|Да| Msg_Limit["Telegram - Лимит исчерпан"]
        Msg_Limit --> EndLimit(("Конец"))
    end

    subgraph Auth ["2. Авторизация студента"]
        GW_Limit -->|Нет| GW_Phone{"Прислан контакт?"}

        GW_Phone -->|Да| DB_Phone[("Postgres - Поиск по phone_number")]
        DB_Phone --> GW_AuthPhone{"Номер найден?"}
        GW_AuthPhone -->|Нет| Msg_NoAuth["Telegram - Нет доступа"]
        Msg_NoAuth --> EndNoAuth(("Конец"))
        GW_AuthPhone -->|Да| DB_Bind[("Postgres - Привязка student_id")]
        DB_Bind --> Msg_OkAuth["Telegram - Авторизация и меню"]
        Msg_OkAuth --> EndAuth(("Конец"))

        GW_Phone -->|Нет| DB_Id[("Postgres - Поиск по student_id")]
        DB_Id --> GW_AuthId{"Авторизован?"}
        GW_AuthId -->|Нет| Req_Phone["Telegram - Запрос контакта"]
        Req_Phone --> EndReq(("Конец"))
    end

    subgraph Routing ["3. Маршрутизация Switch и 3 контура"]
        GW_AuthId -->|Да| R_State[("Redis - Чтение состояния RAG")]
        R_State --> SW{"Switch"}

        SW -->|Кнопки SQL| SQL_Direct[("Postgres readonly - Расписание, Дедлайны, Задания, Посещаемость")]
        SQL_Direct --> FormatSQL["Code - Форматирование ответа"]

        SW -->|Кнопка RAG| R_Set[("Redis - Установка флага RAG")]
        R_Set --> Msg_AskRAG["Telegram - Задайте вопрос по курсу"]
        Msg_AskRAG --> EndAsk(("Конец"))

        SW -->|Вопрос в режиме RAG| Qdrant["Qdrant Vector Store - Ollama bge-m3"]
        Qdrant --> BuildCtx["Code - Сборка контекста"]
        BuildCtx --> Chain["Basic LLM Chain - OpenRouter"]
        Chain --> R_Del[("Redis - Сброс флага RAG")]

        SW -->|Fallback| Agent["AI Agent - Тьютор с защитой от списывания"]
        Agent -.-> LLM["OpenRouter Chat Model"]
        Agent -.-> Mem[("Postgres Chat Memory")]
    end

    subgraph PostProcess ["4. Квота, ответ и логирование"]
        FormatSQL --> R_Inc[("Redis - Increment quota")]
        R_Del --> R_Inc
        Agent --> R_Inc
        R_Inc --> Msg_Ans["Telegram - Ответ с клавиатурой"]
        Msg_Ans --> DB_Log[("Postgres writer - Запись в logs")]
        DB_Log --> EndOk(("Конец"))
    end

    classDef event fill:#1f6feb,stroke:#58a6ff,color:#ffffff,font-weight:bold
    classDef gateway fill:#d29922,stroke:#e3b341,color:#0d1117,font-weight:bold
    classDef agent fill:#8957e5,stroke:#bc8cff,color:#ffffff,font-weight:bold
    classDef errorEnd fill:#da3633,stroke:#f85149,color:#ffffff
    classDef okEnd fill:#238636,stroke:#3fb950,color:#ffffff

    class Start event
    class GW_Limit,GW_Phone,GW_AuthPhone,GW_AuthId,SW gateway
    class Agent,Chain agent
    class EndLimit,EndNoAuth,EndReq errorEnd
    class EndOk,EndAuth,EndAsk okEnd
```

---

## Схема базы данных (ER-диаграмма)

```mermaid
erDiagram
    students {
        BIGINT student_id UK "Telegram ID студента"
        VARCHAR phone_number PK "Номер телефона"
        SMALLINT id_of_group "Номер учебной группы"
        SMALLINT limits "Счетчик запросов"
    }

    schedules {
        SMALLINT id_of_lesson PK "ID занятия"
        SMALLINT id_of_group "Номер группы"
        VARCHAR topic "Тема занятия"
        DATE start_date "Дата проведения"
        SMALLINT duration "Длительность (мин)"
        VARCHAR lecturer "Преподаватель"
        VARCHAR link "Ссылка на занятие"
    }

    attendance {
        BIGINT id PK "ID записи"
        SMALLINT id_of_lesson FK "ID занятия"
        BIGINT student_id FK "Telegram ID студента"
        BOOLEAN was "Присутствовал"
    }

    deadlines {
        SMALLINT id_of_task PK "ID задания"
        DATE deadline "Дата дедлайна"
    }

    assignments {
        SMALLINT id_of_task PK,FK "ID задания"
        BIGINT id_of_student PK,FK "Telegram ID студента"
        VARCHAR name "Название задания"
        TEXT description "Описание задания"
        VARCHAR status "Статус выполнения"
        SMALLINT grade "Оценка"
    }

    logs {
        BIGSERIAL id PK "ID записи"
        TEXT question "Вопрос студента (анонимизировано)"
        TEXT answer "Ответ бота"
        TIMESTAMPTZ created_at "Время запроса"
    }

    students ||--o{ attendance : "student_id"
    schedules ||--o{ attendance : "id_of_lesson"
    students ||--o{ assignments : "id_of_student"
    deadlines ||--o{ assignments : "id_of_task"
```

### Ролевая модель (RBAC) и индексирование

Инициализация в `init-readonly.sql` создаёт три изолированные роли:
* `tutor_readonly` - права только `SELECT` на учебные таблицы и `logs` (используется в SQL-ветках и `/admin/logs`).
* `tutor_writer` - `SELECT/INSERT` в `logs`, `SELECT` и `UPDATE (student_id, limits)` в `students`.
* `tutor_memory` - владелец отдельной схемы `chat_memory` для истории диалогов агента.

Для ускорения выборок на больших объёмах данных добавлены 4 B-tree индекса:
* `idx_schedules_group` на `schedules (id_of_group)`
* `idx_attendance_student` на `attendance (student_id)`
* `idx_assignments_student` на `assignments (id_of_student)`
* `idx_logs_created_at` на `logs (created_at)`

---

## Нагрузочное тестирование (Locust)

Проведено нагрузочное тестирование контура `n8n Queue Mode (2 workers) + Redis + PostgreSQL` при помощи **Locust** на базе, наполненной синтетическими данными до **100 000+ строк** (`attendance` - 100k, `logs` - 100k, `assignments` - 50k, `schedules` - 1k).

**Параметры обоих прогонов:** `20` одновременных пользователей (`spawn rate = 4/s`), длительность `60 с`, `0%` ошибок (`0 fails`), идентичный размер ответов (без срабатывания rate-limit).

### Сравнение: Без индексов vs С B-tree индексами

| Сценарий / Эндпоинт | Запросов (без → с) | p50, мс (без → с) | Avg, мс (без → с) | p95, мс (без → с) | p99, мс (без → с) | Max, мс (без → с) | Ошибки |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `POST SQL: Посещаемость` *(100k строк)* | 65 → 69 | 75 → **68** (−9.3%) | 84.5 → **75.2** (−11.0%) | 130 → **120** (−7.7%) | 200 → **145** (−27.4%) | 201 → **145** (−27.9%) | 0% |
| `POST SQL: Дедлайн` *(JOIN 50k строк)* | 60 → 56 | 71 → **67** (−5.6%) | 84.4 → **75.6** (−10.5%) | 160 → **120** (−25.0%) | 210 → **188** (−10.5%) | 212 → **188** (−11.3%) | 0% |
| `POST SQL: Расписание` *(1k строк)* | 73 → 73 | 71 → **68** (−4.2%) | 80.6 → **77.4** (−3.9%) | 170 → **120** (−29.4%) | 199 → 210 (+5.3%) | 199 → 214 (+7.5%) | 0% |
| `POST SQL: Задания и оценки` *(50k строк)* | 68 → 76 | 73 → **72** (−1.4%) | 78.6 → 82.6 (+5.1%) | 120 → 150 (+25.0%) | 150 → 205 (+36.8%) | 153 → 205 (+34.0%) | 0% |
| `GET /admin/stats` *(100k логов)* | 23 → 18 | 45 → **43** (−4.4%) | 49.5 → **48.5** (−1.9%) | 66 → 110 *(18 reqs)* | 117 → **110** (−6.0%) | 117 → **115** (−1.7%) | 0% |
| **Итого (Aggregated)** | **289 → 292** | **72 → 68 (−5.6%)** | **79.3 → 76.1 (−4.1%)** | **140 → 130 (−7.1%)** | **200 → 190 (−5.0%)** | **212 → 214 (+0.9%)** | **0%** |

**Ключевые наблюдения:**
* Система стабильно выдерживает нагрузку (`4.91 RPS`, `0%` ошибок) с медианой ответа **68 мс** и `p95 = 130 мс`.
* Наибольший эффект от индексов виден на самых тяжёлых таблицах: у `Посещаемости` (100k строк) среднее время снизилось на **11.0%**, а `p99` / `Max` - на **27.4–27.9%**; у `Дедлайнов` (`JOIN` 50k строк) `p95` снизился на **25.0%**.
* Около `60–65 мс` в каждом HTTP-ответе составляют постоянные накладные расходы самого контура `n8n Queue Mode` (постановка задачи в BullMQ/Redis + запуск нод). На 100k строках данные помещаются в оперативный кэш PostgreSQL (`shared_buffers`), поэтому основной выигрыш от B-tree индексов - сглаживание хвостов (`p95`/`p99`) и запас масштабируемости при росте БД.

---

## Admin REST API

Все административные эндпоинты (воркфлоу `Admin panel.json`) защищены заголовком `X-Admin-Token` (Header Auth).

| Метод | Путь | Описание |
| :--- | :--- | :--- |
| `GET` | `/webhook/admin/stats` | Сводная статистика: всего сообщений, сообщений за сегодня, авторизованных студентов |
| `GET` | `/webhook/admin/logs` | Выгрузка таблицы `logs` в формате CSV (`logs.csv`) |
| `POST` | `/webhook/admin/reset-limit` | Сброс суточного лимита в Redis по `{"student_id": 123456789}` |
| `GET` | `/webhook/health` | Проверка доступности PostgreSQL (`SELECT 1`) и Redis (`INFO`) |

**Пример проверки (PowerShell):**

```powershell
$headers = @{ "X-Admin-Token" = "YOUR_ADMIN_TOKEN" }

# Статистика
Invoke-RestMethod -Uri "[http://127.0.0.1:5678/webhook/admin/stats](http://127.0.0.1:5678/webhook/admin/stats)" -Method Get -Headers $headers

# Выгрузка логов в CSV
Invoke-WebRequest -Uri "[http://127.0.0.1:5678/webhook/admin/logs](http://127.0.0.1:5678/webhook/admin/logs)" -Method Get -Headers $headers -OutFile "logs.csv"

# Сброс суточного лимита студента
$body = @{ student_id = 111111111 } | ConvertTo-Json
Invoke-RestMethod -Uri "[http://127.0.0.1:5678/webhook/admin/reset-limit](http://127.0.0.1:5678/webhook/admin/reset-limit)" `
  -Method Post -Headers $headers -ContentType "application/json" -Body $body
```

---

## Быстрый старт

### 1. Подготовка окружения

```bash
git clone [https://github.com/fffcdf/Ai-agent-SAEP.git](https://github.com/fffcdf/Ai-agent-SAEP.git)
cd Ai-agent-SAEP
cp .env.example .env
```

Заполните `.env` своими значениями (`POSTGRES_*`, `N8N_ENCRYPTION_KEY`, `WEBHOOK_URL` / `N8N_WEBHOOK_URL`).

### 2. Запуск стека

```bash
docker compose up -d
```

При первом старте PostgreSQL автоматически применит `init-readonly.sql`: создаст таблицы, B-tree индексы, роли RBAC и тестовые записи.

### 3. Импорт воркфлоу в n8n

1. Откройте интерфейс n8n: `http://localhost:5678`.
2. Импортируйте основной воркфлоу бота и `Admin panel.json`.
3. Подключите Credentials в n8n:
   * **PostgreSQL:** `tutor_readonly`, `tutor_writer`, `tutor_memory` (хост `postgres`, порт `5432`).
   * **Redis:** хост `redis`, порт `6379`.
   * **Qdrant:** `http://qdrant:6333`.
   * **Ollama:** `http://host.docker.internal:11434` (предварительно выполните `ollama pull bge-m3`).
   * **Telegram Bot API** и **OpenRouter API**.
   * **Header Auth** для `Admin panel` (`X-Admin-Token`).
4. Активируйте оба воркфлоу (**Active: ON**).