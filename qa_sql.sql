-- ============================================================================
-- QA_TESTING.sql
-- Тестирование сервиса продажи билетов (роль: тестировщик данных / QA)
--
-- Предусловие: скрипт concert.sql уже выполнен (схема + сид).
-- База: concert
--
-- Файл идёт в порядке шагов тестирования:
--   ШАГ 1 — Структура, сквозной сценарий, поиск дефектов
--   ШАГ 2 — Гонка за одно место (NFR1), выполняется в ДВУХ окнах
--   ШАГ 3 — Нагрузочное тестирование (NFR1/NFR4) через pgbench
--   ШАГ 4 — Возврат билета по ступенчатым правилам (FR7)
--   ШАГ 5 — Финальные проверки для отчёта
-- ============================================================================


-- ============================================================================
-- ШАГ 1. СТРУКТУРА, СКВОЗНОЙ СЦЕНАРИЙ, ПОИСК ДЕФЕКТОВ
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1.1. Проверка структуры БД после выполнения concert.sql
-- Ожидание: tables=17, views=3, roles=4, events=1, tickets=5, refunds=1
-- ----------------------------------------------------------------------------
SELECT 'tables' AS what, count(*)::text AS cnt
FROM information_schema.tables
WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
UNION ALL
SELECT 'views', count(*)::text FROM information_schema.views WHERE table_schema = 'public'
UNION ALL
SELECT 'roles', count(*)::text FROM pg_roles WHERE rolname LIKE 'app_%'
UNION ALL
SELECT 'events', count(*)::text FROM event
UNION ALL
SELECT 'tickets', count(*)::text FROM ticket
UNION ALL
SELECT 'refunds', count(*)::text FROM refund;

-- ----------------------------------------------------------------------------
-- 1.2. Проверка fn_refund_ticket (в сиде уже есть вызов fn_refund_ticket(1,1))
-- Ожидание: функция возвращает refund_id (число), без ошибок синтаксиса
-- ----------------------------------------------------------------------------
SELECT fn_refund_ticket(1, 2);
-- Фактический результат: 2 (refund_id=2)

-- ----------------------------------------------------------------------------
-- 1.3. Состояние билетов и возвратов после сида
-- ----------------------------------------------------------------------------
SELECT ticket_id, event_seat_id, price, status FROM ticket ORDER BY ticket_id;
SELECT refund_id, ticket_id, reason, refund_percent, amount, status
FROM refund ORDER BY refund_id;

-- ----------------------------------------------------------------------------
-- 1.4. Проверка отчёта v_report_event_sales — поиск дефекта FR10
-- Ожидание: total_refunded_amount = 6000.00 (два возврата по 3000)
-- Фактический результат: 0 → ДЕФЕКТ FR10 (см. отчёт QA)
-- ----------------------------------------------------------------------------
SELECT * FROM v_report_event_sales;


-- ============================================================================
-- ШАГ 2. ТЕСТ ГОНКИ ЗА ОДНО МЕСТО (NFR1)
-- ============================================================================
-- ВНИМАНИЕ: этот тест выполняется В ДВУХ ОКНАХ pgAdmin ОДНОВРЕМЕННО.
-- Ниже — что делать в каждом окне. Заранее подготовьте два Query Tool.
-- ----------------------------------------------------------------------------

-- ----------------------------------------------------------------------------
-- 2.1. Подготовка (одно окно, любой)
-- ----------------------------------------------------------------------------

-- 2.1.1. Найти свободное место события 1 (партер/VIP, не танцпол)
SELECT es.event_seat_id, es.status, s.row_label, s.seat_number
FROM event_seat es
JOIN seat s ON s.seat_id = es.seat_id
WHERE es.event_id = 1 AND es.status IN ('FREE','REFUNDED')
ORDER BY es.event_seat_id
LIMIT 10;
-- Возьмём, например, event_seat_id = 3 (подставьте свой)

-- 2.1.2. Создать второго покупателя (чтобы не мешали старые брони)
INSERT INTO customer (full_name, email)
VALUES ('Тест Гонки', 'race@test.local')
RETURNING customer_id;
-- Фактический результат: customer_id = 3

-- ----------------------------------------------------------------------------
-- 2.2. ОКНО 1 — бронируем первым покупателем и НЕ коммитим
-- ----------------------------------------------------------------------------
BEGIN;

SELECT fn_reserve_seats(3, ARRAY[3]);
-- Должно вернуть order_id. Транзакцию НЕ коммитим — оставляем BEGIN открытым.

-- ----------------------------------------------------------------------------
-- 2.3. ОКНО 2 — параллельно бронируем тем же местом другим покупателем
-- ----------------------------------------------------------------------------
SELECT fn_reserve_seats(1, ARRAY[3]);
-- Ожидание: запрос "висит" (ждёт FOR UPDATE), пока окно 1 не сделает COMMIT.

-- ----------------------------------------------------------------------------
-- 2.4. ОКНО 1 — освобождаем блокировку
-- ----------------------------------------------------------------------------
COMMIT;

-- ----------------------------------------------------------------------------
-- 2.5. ОКНО 2 — после COMMIT в окне 1
-- Ожидание: ошибка "Место (event_seat_id=3) уже занято (статус: HELD)"
-- Фактический результат: ошибка получена ✅ NFR1 Pass
-- ----------------------------------------------------------------------------


-- ============================================================================
-- ШАГ 3. НАГРУЗОЧНОЕ ТЕСТИРОВАНИЕ (NFR1, NFR4)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 3.1. Подготовка данных для нагрузки
-- ----------------------------------------------------------------------------

-- 3.1.1. Новый зал (id=2)
INSERT INTO hall (venue_id, name) VALUES (1, 'Зал для нагрузки') RETURNING hall_id;

-- 3.1.2. Секторы: партер (id=4) и танцпол (id=5)
INSERT INTO sector (hall_id, name) VALUES (2, 'Партер-нагр'), (2, 'Танцпол-нагр')
RETURNING sector_id;

-- 3.1.3. 2000 обычных мест
INSERT INTO seat (sector_id, category_id, row_label, seat_number)
SELECT 4, 1, ((gs-1)/50 + 1)::text, ((gs-1)%50 + 1)
FROM generate_series(1, 2000) gs;

-- 3.1.4. 500 танцпол-мест
INSERT INTO seat (sector_id, category_id, row_label, seat_number)
SELECT 5, 3, '-', gs FROM generate_series(1, 500) gs;

-- 3.1.5. Событие 2 (через 30 дней — цена стабильна)
INSERT INTO event (hall_id, title, event_type, starts_at, ends_at)
VALUES (2, 'Нагрузочный концерт', 'CONCERT',
        now() + interval '30 days',
        now() + interval '30 days 3 hours')
RETURNING event_id;
-- Триггер сам создаст 2500 записей event_seat

-- 3.1.6. Ценовые правила
SELECT fn_set_price_rule(2, 1, 1, 3000.00);  -- STANDARD
SELECT fn_set_price_rule(2, 3, 1, 2000.00);  -- DANCEFLOOR

-- 3.1.7. Проверка: 2500 мест, все FREE
SELECT count(*) FROM event_seat WHERE event_id = 2;
SELECT count(*) FROM event_seat WHERE event_id = 2 AND status = 'FREE';

-- 3.1.8. 1000 нагрузочных покупателей
INSERT INTO customer (full_name, email)
SELECT 'Нагрузка ' || gs, 'load' || gs || '@test.local'
FROM generate_series(1, 1000) gs;

-- 3.1.9. Диапазоны для race.sql (подставить в файл pgbench)
-- Ожидание: min_parter=65, max_parter=2064
SELECT min(es.event_seat_id) AS min_parter,
       max(es.event_seat_id) AS max_parter,
       count(*)              AS cnt_parter
FROM event_seat es
JOIN seat s ON s.seat_id = es.seat_id
WHERE es.event_id = 2 AND s.category_id = 1;

-- Ожидание: min_cust=4, max_cust=1003
SELECT min(customer_id) AS min_cust,
       max(customer_id) AS max_cust,
       count(*)         AS cnt_cust
FROM customer WHERE email LIKE 'load%@test.local';

-- ----------------------------------------------------------------------------
-- 3.2. Проверка лимита соединений
-- ----------------------------------------------------------------------------
SHOW max_connections;
-- Фактический результат: 100

-- ----------------------------------------------------------------------------
-- 3.3. pgbench — выполняется в терминале, не в pgAdmin
-- ----------------------------------------------------------------------------
-- Маленький прогон (проверка, что race.sql валиден):
--   pgbench -U postgres -d concert -n -c 10 -j 2 -T 10 -f C:\1polytech\db_5\race.sql
-- Ожидание: 27220 транзакций, 0 failed, latency ~3.5 мс
--
-- Боевой прогон (с учётом max_connections=100):
--   pgbench -U postgres -d concert -n -c 80 -j 1 -T 60 -f C:\1polytech\db_5\race.sql
-- Фактический результат: 287891 транзакций, 0 failed, latency 14.45 мс, TPS 5535.79

-- ----------------------------------------------------------------------------
-- 3.4. Проверка двойной продажи после нагрузки
-- Ожидание: 0 строк в обоих запросах
-- ----------------------------------------------------------------------------

-- 3.4.1. Две активные брони на одно место?
SELECT event_seat_id, count(*) AS cnt
FROM reservation
WHERE status = 'ACTIVE'
GROUP BY event_seat_id
HAVING count(*) > 1;

-- 3.4.2. Два активных билета на одно место?
SELECT event_seat_id, count(*) AS cnt
FROM ticket
WHERE status = 'ACTIVE'
GROUP BY event_seat_id
HAVING count(*) > 1;


-- ============================================================================
-- ШАГ 4. ТЕСТ ВОЗВРАТА БИЛЕТА ПО СТУПЕНЧАТЫМ ПРАВИЛАМ (FR7)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 4.1. Подготовка: новый покупатель, бронь 3 мест, оплата, 3 билета
-- ----------------------------------------------------------------------------

-- 4.1.1. Новый покупатель
INSERT INTO customer (full_name, email)
VALUES ('Тест Возврат', 'refund_test@test.local')
RETURNING customer_id;
-- Фактический результат: customer_id = 1004

-- 4.1.2. Свободные партер-места события 1 (нужно 3)
SELECT es.event_seat_id
FROM event_seat es
JOIN seat s ON s.seat_id = es.seat_id
WHERE es.event_id = 1 AND s.category_id = 1 AND es.status = 'FREE'
ORDER BY es.event_seat_id
LIMIT 3;
-- Использованы места 5, 6, 7

-- 4.1.3. Бронируем 3 места
SELECT fn_reserve_seats(1004, ARRAY[5, 6, 7]);
-- Фактический результат: order_id = 315148

-- 4.1.4. Создаём платёж
SELECT fn_create_payment(315148);
-- Фактический результат: payment_id = 2

-- 4.1.5. Подтверждаем платёж (создаются 3 билета)
CALL sp_process_payment_callback(2, 'gw_refund_test', true);

-- 4.1.6. Проверяем билеты и брони
SELECT t.ticket_id, t.event_seat_id, t.price, t.status
FROM ticket t
JOIN reservation r ON r.reservation_id = t.reservation_id
WHERE r.order_id = 315148
ORDER BY t.ticket_id;
-- Фактический результат: ticket_id 6, 7, 8 — все ACTIVE, price=3000.00

SELECT reservation_id, event_seat_id, price_snapshot, status
FROM reservation WHERE order_id = 315148 ORDER BY reservation_id;
-- Все CONVERTED

SELECT event_seat_id, status FROM event_seat WHERE event_seat_id IN (5, 6, 7);
-- Все SOLD

-- ----------------------------------------------------------------------------
-- 4.2. Кейс 1 — возврат 100% (до события > 72 ч)
-- Ожидание: refund_percent=100, amount=3000.00, reason=CUSTOMER
-- ----------------------------------------------------------------------------
UPDATE event SET starts_at = now() + interval '80 hours',
                 ends_at   = now() + interval '83 hours'
WHERE event_id = 1;

SELECT fn_refund_ticket(1004, 6);
-- Фактический результат: refund_id = 5

SELECT refund_id, ticket_id, refund_percent, amount, reason, status
FROM refund WHERE ticket_id = 6;
-- Фактический результат: percent=100, amount=3000.00, CUSTOMER, PENDING ✅

-- ----------------------------------------------------------------------------
-- 4.3. Кейс 2 — возврат 50% (24–72 ч)
-- Ожидание: refund_percent=50, amount=1500.00
-- ----------------------------------------------------------------------------
UPDATE event SET starts_at = now() + interval '30 hours',
                 ends_at   = now() + interval '33 hours'
WHERE event_id = 1;

SELECT fn_refund_ticket(1004, 7);
-- Фактический результат: refund_id = 6

SELECT refund_id, ticket_id, refund_percent, amount, reason, status
FROM refund WHERE ticket_id = 7;
-- Фактический результат: percent=50, amount=1500.00 ✅

-- ----------------------------------------------------------------------------
-- 4.4. Кейс 3 — отказ (< 24 ч)
-- Ожидание: ERROR "Возврат невозможен: до начала события осталось менее 24 часов"
-- ----------------------------------------------------------------------------
UPDATE event SET starts_at = now() + interval '10 hours',
                 ends_at   = now() + interval '13 hours'
WHERE event_id = 1;

SELECT fn_refund_ticket(1004, 8);
-- Фактический результат: ошибка получена ✅

-- ----------------------------------------------------------------------------
-- 4.5. Восстановление дат события 1 (обязательно!)
-- ----------------------------------------------------------------------------
UPDATE event SET starts_at = '2026-12-02 22:07:59.434154+03',
                 ends_at   = '2026-12-03 01:07:59.434154+03'
WHERE event_id = 1;


-- ============================================================================
-- ШАГ 5. ФИНАЛЬНЫЕ ПРОВЕРКИ ДЛЯ ОТЧЁТА
-- ============================================================================

-- 5.1. Итоговое состояние билетов
SELECT ticket_id, event_seat_id, price, status FROM ticket ORDER BY ticket_id;

-- 5.2. Итоговое состояние возвратов
SELECT refund_id, payment_id, ticket_id, reservation_id,
       reason, refund_percent, amount, status
FROM refund ORDER BY refund_id;

-- 5.3. Отчёт по событию (здесь и виден дефект FR10)
SELECT * FROM v_report_event_sales;

-- 5.4. Матрица привилегий (после DBA_kassa_changes.sql)
SELECT
    has_function_privilege('app_customer',
        'fn_reserve_seats(bigint,bigint[])', 'EXECUTE')      AS cust_reserve,
    has_function_privilege('app_customer',
        'fn_set_price_rule(bigint,bigint,bigint,numeric)', 'EXECUTE') AS cust_set_price,
    has_function_privilege('app_manager',
        'sp_cancel_event(bigint)', 'EXECUTE')                AS mgr_cancel,
    has_function_privilege('public',
        'fn_reserve_seats(bigint,bigint[])', 'EXECUTE')      AS public_reserve;
-- Ожидание: true, false, true, false


-- ============================================================================
-- ПРИЛОЖЕНИЕ. Файл race.sql для pgbench (сохранить отдельно!)
-- ============================================================================
-- Этот скрипт НЕ выполняется через psql/pgAdmin — его читает pgbench.
-- Сохраните в C:\1polytech\db_5\race.sql и запускайте:
--
--   pgbench -U postgres -d concert -n -c 10 -j 2 -T 10  -f C:\1polytech\db_5\race.sql
--   pgbench -U postgres -d concert -n -c 80 -j 1 -T 60  -f C:\1polytech\db_5\race.sql
--
-- --- Содержимое race.sql ---
-- \set customer_id random(4, 1003)
-- \set seat_id     random(65, 2064)
--
-- BEGIN;
-- SELECT fn_reserve_seats(:customer_id, ARRAY[:seat_id]::bigint[]);
-- ROLLBACK;
-- --- Конец race.sql ---