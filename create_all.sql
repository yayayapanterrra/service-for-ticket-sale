-- ============================================================================
-- 01_schema.sql
-- Сервис продажи билетов: расширения, таблицы, ключи, ограничения, индексы
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS btree_gist;

-- ----------------------------------------------------------------------------
-- 1. Площадки и схемы залов
-- ----------------------------------------------------------------------------

CREATE TABLE venue (
    venue_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name     varchar(200) NOT NULL,
    city     varchar(100) NOT NULL,
    address  varchar(300) NOT NULL,
    CONSTRAINT uq_venue_name_city UNIQUE (name, city)
);

CREATE TABLE hall (
    hall_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    venue_id bigint       NOT NULL REFERENCES venue(venue_id) ON DELETE RESTRICT,
    name     varchar(100) NOT NULL,
    CONSTRAINT uq_hall_venue_name UNIQUE (venue_id, name)
);

CREATE TABLE sector (
    sector_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    hall_id   bigint       NOT NULL REFERENCES hall(hall_id) ON DELETE RESTRICT,
    name      varchar(100) NOT NULL,
    CONSTRAINT uq_sector_hall_name UNIQUE (hall_id, name)
);

CREATE TABLE seat_category (
    category_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code           varchar(20) NOT NULL UNIQUE,
    name           varchar(50) NOT NULL,
    is_auto_assign boolean     NOT NULL DEFAULT false,
    CONSTRAINT chk_seat_category_code CHECK (code IN ('STANDARD', 'VIP', 'DANCEFLOOR'))
);

CREATE TABLE seat (
    seat_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sector_id   bigint      NOT NULL REFERENCES sector(sector_id) ON DELETE RESTRICT,
    category_id bigint      NOT NULL REFERENCES seat_category(category_id) ON DELETE RESTRICT,
    row_label   varchar(10) NOT NULL,
    seat_number int         NOT NULL,
    CONSTRAINT chk_seat_number_positive CHECK (seat_number > 0),
    CONSTRAINT uq_seat_location UNIQUE (sector_id, row_label, seat_number)
);

-- ----------------------------------------------------------------------------
-- 2. События
-- ----------------------------------------------------------------------------

CREATE TABLE event (
    event_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    hall_id      bigint       NOT NULL REFERENCES hall(hall_id) ON DELETE RESTRICT,
    title        varchar(300) NOT NULL,
    event_type   varchar(20)  NOT NULL,
    starts_at    timestamptz  NOT NULL,
    ends_at      timestamptz  NOT NULL,
    status       varchar(20)  NOT NULL DEFAULT 'SCHEDULED',
    cancelled_at timestamptz,
    CONSTRAINT chk_event_type CHECK (event_type IN ('CONCERT', 'THEATRE', 'CINEMA')),
    CONSTRAINT chk_event_dates CHECK (ends_at > starts_at),
    CONSTRAINT chk_event_status CHECK (status IN ('SCHEDULED', 'CANCELLED', 'FINISHED')),
    CONSTRAINT chk_event_cancelled_at CHECK ((status = 'CANCELLED') = (cancelled_at IS NOT NULL)),
    CONSTRAINT excl_event_hall_time EXCLUDE USING gist (
        hall_id WITH =,
        tstzrange(starts_at, ends_at, '[)') WITH &&
    ) WHERE (status <> 'CANCELLED')
);

CREATE TABLE event_seat (
    event_seat_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id      bigint      NOT NULL REFERENCES event(event_id) ON DELETE RESTRICT,
    seat_id       bigint      NOT NULL REFERENCES seat(seat_id) ON DELETE RESTRICT,
    status        varchar(10) NOT NULL DEFAULT 'FREE',
    updated_at    timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_event_seat UNIQUE (event_id, seat_id),
    CONSTRAINT chk_event_seat_status CHECK (status IN ('FREE', 'HELD', 'SOLD', 'REFUNDED'))
);

-- ----------------------------------------------------------------------------
-- 3. Ценообразование
-- ----------------------------------------------------------------------------

CREATE TABLE pricing_scheme (
    scheme_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       varchar(100)  NOT NULL,
    version_no int           NOT NULL,
    min_factor numeric(3, 2) NOT NULL DEFAULT 0.80,
    max_factor numeric(3, 2) NOT NULL DEFAULT 2.00,
    created_at timestamptz   NOT NULL DEFAULT now(),
    CONSTRAINT chk_pricing_scheme_version CHECK (version_no > 0),
    CONSTRAINT chk_pricing_scheme_min CHECK (min_factor > 0),
    CONSTRAINT chk_pricing_scheme_max CHECK (max_factor >= min_factor),
    CONSTRAINT uq_pricing_scheme_name_ver UNIQUE (name, version_no)
);

CREATE TABLE price_coef (
    scheme_id  bigint        NOT NULL REFERENCES pricing_scheme(scheme_id) ON DELETE CASCADE,
    coef_type  varchar(10)   NOT NULL,
    tier_no    smallint      NOT NULL,
    range_from numeric(7, 4) NOT NULL,
    range_to   numeric(7, 4),
    k          numeric(4, 3) NOT NULL,
    PRIMARY KEY (scheme_id, coef_type, tier_no),
    CONSTRAINT chk_price_coef_type CHECK (coef_type IN ('DEMAND', 'TIME')),
    CONSTRAINT chk_price_coef_tier CHECK (tier_no > 0),
    CONSTRAINT chk_price_coef_from CHECK (range_from >= 0),
    CONSTRAINT chk_price_coef_to CHECK (range_to IS NULL OR range_to > range_from),
    CONSTRAINT chk_price_coef_k CHECK (k > 0)
);

CREATE TABLE price_rule (
    rule_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id    bigint         NOT NULL REFERENCES event(event_id) ON DELETE RESTRICT,
    category_id bigint         NOT NULL REFERENCES seat_category(category_id) ON DELETE RESTRICT,
    scheme_id   bigint         NOT NULL REFERENCES pricing_scheme(scheme_id) ON DELETE RESTRICT,
    version_no  int            NOT NULL,
    base_price  numeric(10, 2) NOT NULL,
    valid_from  timestamptz    NOT NULL,
    valid_to    timestamptz,
    CONSTRAINT chk_price_rule_version CHECK (version_no > 0),
    CONSTRAINT chk_price_rule_base CHECK (base_price > 0),
    CONSTRAINT chk_price_rule_dates CHECK (valid_to IS NULL OR valid_to > valid_from),
    CONSTRAINT uq_price_rule_ver UNIQUE (event_id, category_id, version_no)
);

CREATE UNIQUE INDEX uq_price_rule_current
    ON price_rule (event_id, category_id)
    WHERE (valid_to IS NULL);

CREATE TABLE price_history (
    price_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rule_id    bigint         NOT NULL REFERENCES price_rule(rule_id) ON DELETE RESTRICT,
    occupancy  numeric(5, 4)  NOT NULL,
    k_demand   numeric(4, 3)  NOT NULL,
    k_time     numeric(4, 3)  NOT NULL,
    price      numeric(10, 2) NOT NULL,
    valid_from timestamptz    NOT NULL,
    valid_to   timestamptz,
    CONSTRAINT chk_price_history_occ CHECK (occupancy BETWEEN 0 AND 1),
    CONSTRAINT chk_price_history_kd CHECK (k_demand > 0),
    CONSTRAINT chk_price_history_kt CHECK (k_time > 0),
    CONSTRAINT chk_price_history_price CHECK (price > 0),
    CONSTRAINT chk_price_history_dates CHECK (valid_to IS NULL OR valid_to > valid_from)
);

CREATE UNIQUE INDEX uq_price_history_current
    ON price_history (rule_id)
    WHERE (valid_to IS NULL);

-- ----------------------------------------------------------------------------
-- 4. Покупатели и заказы
-- ----------------------------------------------------------------------------

CREATE TABLE customer (
    customer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name   varchar(200) NOT NULL,
    email       varchar(254) NOT NULL UNIQUE,
    phone       varchar(20),
    created_at  timestamptz  NOT NULL DEFAULT now()
);

CREATE TABLE customer_order (
    order_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id  bigint         NOT NULL REFERENCES customer(customer_id) ON DELETE RESTRICT,
    status       varchar(10)    NOT NULL DEFAULT 'PENDING',
    total_amount numeric(12, 2) NOT NULL DEFAULT 0,
    created_at   timestamptz    NOT NULL DEFAULT now(),
    CONSTRAINT chk_order_status CHECK (status IN ('PENDING', 'PAID', 'CANCELLED', 'EXPIRED')),
    CONSTRAINT chk_order_amount CHECK (total_amount >= 0)
);

CREATE UNIQUE INDEX uq_customer_pending_order
    ON customer_order (customer_id)
    WHERE (status = 'PENDING');

CREATE TABLE reservation (
    reservation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id       bigint         NOT NULL REFERENCES customer_order(order_id) ON DELETE RESTRICT,
    event_seat_id  bigint         NOT NULL REFERENCES event_seat(event_seat_id) ON DELETE RESTRICT,
    price_snapshot numeric(10, 2) NOT NULL,
    created_at     timestamptz    NOT NULL DEFAULT now(),
    expires_at     timestamptz    NOT NULL,
    status         varchar(10)    NOT NULL DEFAULT 'ACTIVE',
    CONSTRAINT chk_reservation_price CHECK (price_snapshot > 0),
    CONSTRAINT chk_reservation_dates CHECK (expires_at > created_at),
    CONSTRAINT chk_reservation_status CHECK (status IN ('ACTIVE', 'CONVERTED', 'EXPIRED', 'CANCELLED')),
    CONSTRAINT uq_reservation_id_seat UNIQUE (reservation_id, event_seat_id)
);

CREATE UNIQUE INDEX uq_reservation_active_seat
    ON reservation (event_seat_id)
    WHERE (status = 'ACTIVE');

CREATE TABLE ticket (
    ticket_id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reservation_id bigint         NOT NULL UNIQUE REFERENCES reservation(reservation_id) ON DELETE RESTRICT,
    event_seat_id  bigint         NOT NULL REFERENCES event_seat(event_seat_id) ON DELETE RESTRICT,
    price          numeric(10, 2) NOT NULL,
    status         varchar(10)    NOT NULL DEFAULT 'ACTIVE',
    qr_code        varchar(64)    NOT NULL UNIQUE,
    issued_at      timestamptz    NOT NULL DEFAULT now(),
    CONSTRAINT chk_ticket_price CHECK (price > 0),
    CONSTRAINT chk_ticket_status CHECK (status IN ('ACTIVE', 'REFUNDED')),
    CONSTRAINT fk_ticket_reservation_seat FOREIGN KEY (reservation_id, event_seat_id)
        REFERENCES reservation (reservation_id, event_seat_id)
);

CREATE UNIQUE INDEX uq_ticket_active_seat
    ON ticket (event_seat_id)
    WHERE (status = 'ACTIVE');

-- ----------------------------------------------------------------------------
-- 5. Оплата и возвраты
-- ----------------------------------------------------------------------------

CREATE TABLE payment (
    payment_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id     bigint         NOT NULL REFERENCES customer_order(order_id) ON DELETE RESTRICT,
    amount       numeric(12, 2) NOT NULL,
    status       varchar(10)    NOT NULL DEFAULT 'PENDING',
    external_id  varchar(100)   UNIQUE,
    created_at   timestamptz    NOT NULL DEFAULT now(),
    confirmed_at timestamptz,
    CONSTRAINT chk_payment_amount CHECK (amount > 0),
    CONSTRAINT chk_payment_status CHECK (status IN ('PENDING', 'SUCCEEDED', 'FAILED')),
    CONSTRAINT chk_payment_confirmed CHECK (status <> 'SUCCEEDED' OR confirmed_at IS NOT NULL)
);

CREATE UNIQUE INDEX uq_payment_succeeded_order
    ON payment (order_id)
    WHERE (status = 'SUCCEEDED');

CREATE TABLE refund (
    refund_id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    payment_id     bigint         NOT NULL REFERENCES payment(payment_id) ON DELETE RESTRICT,
    ticket_id      bigint         REFERENCES ticket(ticket_id) ON DELETE RESTRICT,
    reservation_id bigint         REFERENCES reservation(reservation_id) ON DELETE RESTRICT,
    reason         varchar(20)    NOT NULL,
    refund_percent smallint       NOT NULL,
    amount         numeric(12, 2) NOT NULL,
    status         varchar(10)    NOT NULL DEFAULT 'PENDING',
    external_id    varchar(100)   UNIQUE,
    created_at     timestamptz    NOT NULL DEFAULT now(),
    CONSTRAINT chk_refund_target CHECK ((ticket_id IS NOT NULL) <> (reservation_id IS NOT NULL)),
    CONSTRAINT chk_refund_reason CHECK (reason IN ('CUSTOMER', 'EVENT_CANCELLED', 'LATE_PAYMENT')),
    CONSTRAINT chk_refund_percent CHECK (refund_percent IN (50, 100)),
    CONSTRAINT chk_refund_reason_percent CHECK (reason = 'CUSTOMER' OR refund_percent = 100),
    CONSTRAINT chk_refund_amount CHECK (amount > 0),
    CONSTRAINT chk_refund_status CHECK (status IN ('PENDING', 'DONE', 'FAILED'))
);

CREATE UNIQUE INDEX uq_refund_active_ticket
    ON refund (ticket_id)
    WHERE (ticket_id IS NOT NULL AND status <> 'FAILED');

CREATE UNIQUE INDEX uq_refund_active_reservation
    ON refund (reservation_id)
    WHERE (reservation_id IS NOT NULL AND status <> 'FAILED');

-- ----------------------------------------------------------------------------
-- 6. Индексы для производительности под нагрузкой (NFR4)
-- ----------------------------------------------------------------------------

CREATE INDEX idx_hall_venue ON hall (venue_id);
CREATE INDEX idx_sector_hall ON sector (hall_id);
CREATE INDEX idx_seat_sector_cat ON seat (sector_id, category_id);
CREATE INDEX idx_event_hall_time ON event (hall_id, starts_at, ends_at) WHERE status <> 'CANCELLED';
CREATE INDEX idx_event_seat_event_status ON event_seat (event_id, status);
CREATE INDEX idx_event_seat_seat ON event_seat (seat_id);
CREATE INDEX idx_reservation_expires ON reservation (expires_at) WHERE status = 'ACTIVE';
CREATE INDEX idx_reservation_order ON reservation (order_id);
CREATE INDEX idx_ticket_event_seat ON ticket (event_seat_id);
CREATE INDEX idx_payment_order ON payment (order_id);
CREATE INDEX idx_refund_payment ON refund (payment_id);


-- ============================================================================
-- 02_triggers.sql
-- Триггеры целостности: генерация мест события, лимит 6 броней,
-- синхронизация суммы заказа, запрет удаления финансовых записей
-- ============================================================================

-- 1. Автосоздание записей event_seat при создании нового события
CREATE OR REPLACE FUNCTION trg_fn_event_after_insert()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO event_seat (event_id, seat_id, status)
    SELECT NEW.event_id, s.seat_id, 'FREE'
    FROM seat s
    JOIN sector sec ON sec.sector_id = s.sector_id
    WHERE sec.hall_id = NEW.hall_id;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_event_after_insert
    AFTER INSERT ON event
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_event_after_insert();

-- 2. Обновление updated_at при смене статуса места на событие
CREATE OR REPLACE FUNCTION trg_fn_event_seat_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.status IS DISTINCT FROM OLD.status THEN
        NEW.updated_at := now();
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_event_seat_updated_at
    BEFORE UPDATE ON event_seat
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_event_seat_updated_at();

-- 3. Проверка лимита: не более 6 активных мест в брони на одного покупателя
CREATE OR REPLACE FUNCTION trg_fn_reservation_check_limit()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_customer_id bigint;
    v_active_cnt  int;
BEGIN
    IF NEW.status = 'ACTIVE' THEN
        SELECT customer_id INTO v_customer_id
        FROM customer_order
        WHERE order_id = NEW.order_id;

        PERFORM 1 FROM customer WHERE customer_id = v_customer_id FOR UPDATE;

        SELECT count(*) INTO v_active_cnt
        FROM reservation r
        JOIN customer_order o ON o.order_id = r.order_id
        WHERE o.customer_id = v_customer_id
          AND r.status = 'ACTIVE'
          AND r.reservation_id <> COALESCE(NEW.reservation_id, -1);

        IF v_active_cnt >= 6 THEN
            RAISE EXCEPTION 'Превышен лимит: покупатель (id=%) не может удерживать более 6 мест в активной брони', v_customer_id
                USING ERRCODE = 'P0001';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_reservation_check_limit
    BEFORE INSERT OR UPDATE OF status ON reservation
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_reservation_check_limit();

-- 4. Автоматический пересчёт total_amount в customer_order по актуальным броням
CREATE OR REPLACE FUNCTION trg_fn_reservation_sync_order_total()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id bigint;
BEGIN
    v_order_id := COALESCE(NEW.order_id, OLD.order_id);

    UPDATE customer_order
    SET total_amount = COALESCE((
        SELECT sum(price_snapshot)
        FROM reservation
        WHERE order_id = v_order_id
          AND status IN ('ACTIVE', 'CONVERTED')
    ), 0)
    WHERE order_id = v_order_id;

    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_reservation_sync_order_total
    AFTER INSERT OR UPDATE OF status, price_snapshot OR DELETE ON reservation
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_reservation_sync_order_total();

-- 5. NFR3: Сохранность финансовых данных — запрет DELETE в ticket, payment, refund
CREATE OR REPLACE FUNCTION trg_fn_forbid_delete_financial()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'Удаление записей из таблицы % запрещено требованиями сохранности финансовых данных (NFR3)', TG_TABLE_NAME
        USING ERRCODE = 'P0001';
END;
$$;

CREATE TRIGGER trg_forbid_delete_ticket
    BEFORE DELETE ON ticket
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_forbid_delete_financial();

CREATE TRIGGER trg_forbid_delete_payment
    BEFORE DELETE ON payment
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_forbid_delete_financial();

CREATE TRIGGER trg_forbid_delete_refund
    BEFORE DELETE ON refund
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_forbid_delete_financial();


-- ============================================================================
-- 03_functions.sql
-- Хранимые функции и процедуры бизнес-логики
-- ============================================================================

-- Вспомогательная функция: получить актуальную цену для места на событие
CREATE OR REPLACE FUNCTION fn_get_current_seat_price(p_event_seat_id bigint)
RETURNS numeric(10, 2)
LANGUAGE plpgsql
AS $$
DECLARE
    v_price numeric(10, 2);
BEGIN
    SELECT ph.price INTO v_price
    FROM event_seat es
    JOIN seat s ON s.seat_id = es.seat_id
    JOIN price_rule pr ON pr.event_id = es.event_id
                      AND pr.category_id = s.category_id
                      AND pr.valid_to IS NULL
    JOIN price_history ph ON ph.rule_id = pr.rule_id
                         AND ph.valid_to IS NULL
    WHERE es.event_seat_id = p_event_seat_id;

    IF v_price IS NULL THEN
        RAISE EXCEPTION 'Для места на событие (event_seat_id=%) не задано актуальное ценовое правило', p_event_seat_id
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_price;
END;
$$;

-- Вспомогательная функция: получить или создать единственный PENDING-заказ покупателя
CREATE OR REPLACE FUNCTION fn_get_or_create_pending_order(p_customer_id bigint)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM customer WHERE customer_id = p_customer_id) THEN
        RAISE EXCEPTION 'Покупатель (id=%) не найден', p_customer_id USING ERRCODE = 'P0002';
    END IF;

    SELECT order_id INTO v_order_id
    FROM customer_order
    WHERE customer_id = p_customer_id
      AND status = 'PENDING'
    FOR UPDATE;

    IF v_order_id IS NULL THEN
        INSERT INTO customer_order (customer_id, status, total_amount)
        VALUES (p_customer_id, 'PENDING', 0)
        RETURNING order_id INTO v_order_id;
    END IF;

    RETURN v_order_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 1. FR4: Бронирование выбранных конкретных мест (на 15 минут)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_reserve_seats(
    p_customer_id    bigint,
    p_event_seat_ids bigint[]
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id      bigint;
    v_es_id         bigint;
    v_es_status     varchar(10);
    v_event_status  varchar(20);
    v_event_starts  timestamptz;
    v_is_auto       boolean;
    v_price         numeric(10, 2);
    v_now           timestamptz := now();
    v_sorted_ids    bigint[];
BEGIN
    IF p_event_seat_ids IS NULL OR array_length(p_event_seat_ids, 1) IS NULL THEN
        RAISE EXCEPTION 'Список мест для бронирования пуст' USING ERRCODE = 'P0001';
    END IF;

    SELECT array_agg(DISTINCT x ORDER BY x) INTO v_sorted_ids
    FROM unnest(p_event_seat_ids) AS x;

    v_order_id := fn_get_or_create_pending_order(p_customer_id);

    FOREACH v_es_id IN ARRAY v_sorted_ids LOOP
        SELECT es.status, e.status, e.starts_at, sc.is_auto_assign
        INTO v_es_status, v_event_status, v_event_starts, v_is_auto
        FROM event_seat es
        JOIN event e ON e.event_id = es.event_id
        JOIN seat s ON s.seat_id = es.seat_id
        JOIN seat_category sc ON sc.category_id = s.category_id
        WHERE es.event_seat_id = v_es_id
        FOR UPDATE OF es;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Место на событие (event_seat_id=%) не найдено', v_es_id USING ERRCODE = 'P0002';
        END IF;

        IF v_is_auto THEN
            RAISE EXCEPTION 'Место (event_seat_id=%) относится к танцполу; используйте бронирование по количеству', v_es_id
                USING ERRCODE = 'P0001';
        END IF;

        IF v_event_status <> 'SCHEDULED' OR v_event_starts <= v_now THEN
            RAISE EXCEPTION 'Продажа и бронь на данное событие закрыты' USING ERRCODE = 'P0001';
        END IF;

        IF v_es_status NOT IN ('FREE', 'REFUNDED') THEN
            RAISE EXCEPTION 'Место (event_seat_id=%) уже занято (статус: %)', v_es_id, v_es_status
                USING ERRCODE = 'P0001';
        END IF;

        v_price := fn_get_current_seat_price(v_es_id);

        UPDATE event_seat
        SET status = 'HELD'
        WHERE event_seat_id = v_es_id;

        INSERT INTO reservation (order_id, event_seat_id, price_snapshot, created_at, expires_at, status)
        VALUES (v_order_id, v_es_id, v_price, v_now, v_now + interval '15 minutes', 'ACTIVE');
    END LOOP;

    RETURN v_order_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. FR4: Бронирование мест на танцпол по количеству (автоподбор)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_reserve_dancefloor(
    p_customer_id bigint,
    p_event_id    bigint,
    p_quantity    int
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id     bigint;
    v_event_status varchar(20);
    v_event_starts timestamptz;
    v_picked_ids   bigint[];
    v_es_id        bigint;
    v_price        numeric(10, 2);
    v_now          timestamptz := now();
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Количество билетов должно быть больше 0' USING ERRCODE = 'P0001';
    END IF;

    SELECT status, starts_at INTO v_event_status, v_event_starts
    FROM event
    WHERE event_id = p_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Событие (id=%) не найдено', p_event_id USING ERRCODE = 'P0002';
    END IF;

    IF v_event_status <> 'SCHEDULED' OR v_event_starts <= v_now THEN
        RAISE EXCEPTION 'Продажа билетов на событие (id=%) закрыта', p_event_id USING ERRCODE = 'P0001';
    END IF;

    SELECT array_agg(sub.event_seat_id ORDER BY sub.event_seat_id)
    INTO v_picked_ids
    FROM (
        SELECT es.event_seat_id
        FROM event_seat es
        JOIN seat s ON s.seat_id = es.seat_id
        JOIN seat_category sc ON sc.category_id = s.category_id
        WHERE es.event_id = p_event_id
          AND sc.is_auto_assign = true
          AND es.status IN ('FREE', 'REFUNDED')
        ORDER BY s.seat_number
        LIMIT p_quantity
        FOR UPDATE OF es SKIP LOCKED
    ) sub;

    IF COALESCE(array_length(v_picked_ids, 1), 0) < p_quantity THEN
        RAISE EXCEPTION 'Недостаточно свободных билетов на танцпол (запрошено: %, доступно: %)',
            p_quantity, COALESCE(array_length(v_picked_ids, 1), 0)
            USING ERRCODE = 'P0001';
    END IF;

    v_order_id := fn_get_or_create_pending_order(p_customer_id);
    v_price := fn_get_current_seat_price(v_picked_ids[1]);

    FOREACH v_es_id IN ARRAY v_picked_ids LOOP
        UPDATE event_seat
        SET status = 'HELD'
        WHERE event_seat_id = v_es_id;

        INSERT INTO reservation (order_id, event_seat_id, price_snapshot, created_at, expires_at, status)
        VALUES (v_order_id, v_es_id, v_price, v_now, v_now + interval '15 minutes', 'ACTIVE');
    END LOOP;

    RETURN v_order_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 3. FR4: Досрочная отмена брони покупателем
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_cancel_reservation(
    p_customer_id    bigint,
    p_reservation_id bigint
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id      bigint;
    v_event_seat_id bigint;
    v_res_status    varchar(10);
    v_owner_id      bigint;
BEGIN
    SELECT r.order_id, r.event_seat_id, r.status, o.customer_id
    INTO v_order_id, v_event_seat_id, v_res_status, v_owner_id
    FROM reservation r
    JOIN customer_order o ON o.order_id = r.order_id
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE OF r, o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Бронь (id=%) не найдена', p_reservation_id USING ERRCODE = 'P0002';
    END IF;

    IF v_owner_id <> p_customer_id THEN
        RAISE EXCEPTION 'Бронь (id=%) не принадлежит покупателю (id=%)', p_reservation_id, p_customer_id
            USING ERRCODE = 'P0001';
    END IF;

    IF v_res_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Отменить можно только активную бронь (текущий статус: %)', v_res_status
            USING ERRCODE = 'P0001';
    END IF;

    UPDATE reservation
    SET status = 'CANCELLED'
    WHERE reservation_id = p_reservation_id;

    UPDATE event_seat
    SET status = 'FREE'
    WHERE event_seat_id = v_event_seat_id;

    IF NOT EXISTS (
        SELECT 1 FROM reservation
        WHERE order_id = v_order_id AND status = 'ACTIVE'
    ) THEN
        UPDATE customer_order
        SET status = 'CANCELLED'
        WHERE order_id = v_order_id AND status = 'PENDING';
    END IF;
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. FR5 & Правило 8 & NFR2: Инициация и обработка ответа платёжного шлюза
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_create_payment(p_order_id bigint)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_status varchar(10);
    v_total        numeric(12, 2);
    v_payment_id   bigint;
BEGIN
    SELECT status, total_amount INTO v_order_status, v_total
    FROM customer_order
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ (id=%) не найден', p_order_id USING ERRCODE = 'P0002';
    END IF;

    IF v_order_status <> 'PENDING' THEN
        RAISE EXCEPTION 'Оплатить можно только заказ в статусе PENDING (текущий: %)', v_order_status
            USING ERRCODE = 'P0001';
    END IF;

    IF v_total <= 0 OR NOT EXISTS (
        SELECT 1 FROM reservation WHERE order_id = p_order_id AND status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'В заказе (id=%) нет активных броней для оплаты', p_order_id
            USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO payment (order_id, amount, status)
    VALUES (p_order_id, v_total, 'PENDING')
    RETURNING payment_id INTO v_payment_id;

    RETURN v_payment_id;
END;
$$;

CREATE OR REPLACE PROCEDURE sp_process_payment_callback(
    p_payment_id  bigint,
    p_external_id varchar(100),
    p_is_success  boolean
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_pay         payment%ROWTYPE;
    v_rec         record;
    v_es_status   varchar(10);
    v_ev_status   varchar(20);
    v_ev_starts   timestamptz;
    v_now         timestamptz := now();
    v_issued_cnt  int := 0;
BEGIN
    IF p_external_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM payment WHERE external_id = p_external_id AND payment_id <> p_payment_id
    ) THEN
        RETURN;
    END IF;

    SELECT * INTO v_pay
    FROM payment
    WHERE payment_id = p_payment_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Платёж (id=%) не найден', p_payment_id USING ERRCODE = 'P0002';
    END IF;

    IF v_pay.status IN ('SUCCEEDED', 'FAILED') THEN
        RETURN;
    END IF;

    IF NOT p_is_success THEN
        UPDATE payment
        SET status = 'FAILED',
            external_id = COALESCE(p_external_id, external_id)
        WHERE payment_id = p_payment_id;
        RETURN;
    END IF;

    UPDATE payment
    SET status = 'SUCCEEDED',
        external_id = COALESCE(p_external_id, external_id),
        confirmed_at = v_now
    WHERE payment_id = p_payment_id;

    FOR v_rec IN
        SELECT r.*
        FROM reservation r
        WHERE r.order_id = v_pay.order_id
          AND r.status IN ('ACTIVE', 'EXPIRED')
        ORDER BY r.event_seat_id
        FOR UPDATE OF r
    LOOP
        SELECT es.status, e.status, e.starts_at
        INTO v_es_status, v_ev_status, v_ev_starts
        FROM event_seat es
        JOIN event e ON e.event_id = es.event_id
        WHERE es.event_seat_id = v_rec.event_seat_id
        FOR UPDATE OF es;

        IF v_rec.status = 'ACTIVE' AND v_rec.expires_at > v_now AND v_ev_status = 'SCHEDULED' AND v_ev_starts > v_now THEN
            UPDATE reservation SET status = 'CONVERTED' WHERE reservation_id = v_rec.reservation_id;
            UPDATE event_seat SET status = 'SOLD' WHERE event_seat_id = v_rec.event_seat_id;

            INSERT INTO ticket (reservation_id, event_seat_id, price, status, qr_code, issued_at)
            VALUES (
                v_rec.reservation_id,
                v_rec.event_seat_id,
                v_rec.price_snapshot,
                'ACTIVE',
                md5(v_rec.reservation_id::text || '-' || v_rec.event_seat_id::text || '-' || clock_timestamp()::text),
                v_now
            );
            v_issued_cnt := v_issued_cnt + 1;

        ELSIF v_ev_status = 'SCHEDULED'
          AND v_ev_starts > v_now
          AND (
              (v_rec.status = 'ACTIVE' AND v_es_status = 'HELD')
              OR (v_rec.status = 'EXPIRED' AND v_es_status IN ('FREE', 'REFUNDED'))
          )
        THEN
            UPDATE reservation SET status = 'CONVERTED' WHERE reservation_id = v_rec.reservation_id;
            UPDATE event_seat SET status = 'SOLD' WHERE event_seat_id = v_rec.event_seat_id;

            INSERT INTO ticket (reservation_id, event_seat_id, price, status, qr_code, issued_at)
            VALUES (
                v_rec.reservation_id,
                v_rec.event_seat_id,
                v_rec.price_snapshot,
                'ACTIVE',
                md5(v_rec.reservation_id::text || '-' || v_rec.event_seat_id::text || '-' || clock_timestamp()::text),
                v_now
            );
            v_issued_cnt := v_issued_cnt + 1;

        ELSE
            IF v_rec.status = 'ACTIVE' THEN
                UPDATE reservation SET status = 'EXPIRED' WHERE reservation_id = v_rec.reservation_id;
            END IF;

            INSERT INTO refund (payment_id, reservation_id, reason, refund_percent, amount, status)
            VALUES (p_payment_id, v_rec.reservation_id, 'LATE_PAYMENT', 100, v_rec.price_snapshot, 'PENDING');
        END IF;
    END LOOP;

    UPDATE customer_order
    SET status = CASE WHEN v_issued_cnt > 0 THEN 'PAID' ELSE 'EXPIRED' END
    WHERE order_id = v_pay.order_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. FR7 & Правило 6: Возврат билета покупателем по ступенчатым правилам
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_refund_ticket(
    p_customer_id bigint,
    p_ticket_id   bigint
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_ticket        ticket%ROWTYPE;
    v_owner_id      bigint;
    v_payment_id    bigint;
    v_ev_status     varchar(20);
    v_ev_starts     timestamptz;
    v_hours_left    numeric;
    v_percent       smallint;
    v_refund_amount numeric(12, 2);
    v_refund_id     bigint;
BEGIN
    SELECT t.*, o.customer_id, e.status, e.starts_at
    INTO v_ticket.ticket_id, v_ticket.reservation_id, v_ticket.event_seat_id,
         v_ticket.price, v_ticket.status, v_ticket.qr_code, v_ticket.issued_at,
         v_owner_id, v_ev_status, v_ev_starts
    FROM ticket t
    JOIN reservation r ON r.reservation_id = t.reservation_id
    JOIN customer_order o ON o.order_id = r.order_id
    JOIN event_seat es ON es.event_seat_id = t.event_seat_id
    JOIN event e ON e.event_id = es.event_id
    WHERE t.ticket_id = p_ticket_id
    FOR UPDATE OF t;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Билет (id=%) не найден', p_ticket_id USING ERRCODE = 'P0002';
    END IF;

    IF v_owner_id <> p_customer_id THEN
        RAISE EXCEPTION 'Билет (id=%) не принадлежит покупателю (id=%)', p_ticket_id, p_customer_id
            USING ERRCODE = 'P0001';
    END IF;

    IF v_ticket.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Билет (id=%) уже возвращён или недействителен', p_ticket_id USING ERRCODE = 'P0001';
    END IF;

    IF v_ev_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Событие отменено — возврат оформляется автоматически в размере 100%%' USING ERRCODE = 'P0001';
    END IF;

    v_hours_left := EXTRACT(EPOCH FROM (v_ev_starts - now())) / 3600.0;

    IF v_hours_left > 72 THEN
        v_percent := 100;
    ELSIF v_hours_left >= 24 THEN
        v_percent := 50;
    ELSE
        RAISE EXCEPTION 'Возврат невозможен: до начала события осталось менее 24 часов' USING ERRCODE = 'P0001';
    END IF;

    SELECT p.payment_id INTO v_payment_id
    FROM payment p
    JOIN customer_order o ON o.order_id = p.order_id
    JOIN reservation r ON r.order_id = o.order_id
    WHERE r.reservation_id = v_ticket.reservation_id
      AND p.status = 'SUCCEEDED';

    v_refund_amount := round(v_ticket.price * v_percent / 100.0, 2);

    UPDATE ticket SET status = 'REFUNDED' WHERE ticket_id = p_ticket_id;
    UPDATE event_seat SET status = 'REFUNDED' WHERE event_seat_id = v_ticket.event_seat_id;

    INSERT INTO refund (payment_id, ticket_id, reason, refund_percent, amount, status)
    VALUES (v_payment_id, p_ticket_id, 'CUSTOMER', v_percent, v_refund_amount, 'PENDING')
    RETURNING refund_id INTO v_refund_id;

    RETURN v_refund_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 6. FR11: Отмена события менеджером
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_cancel_event(p_event_id bigint)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status varchar(20);
    v_now    timestamptz := now();
    v_rec    record;
BEGIN
    SELECT status INTO v_status
    FROM event
    WHERE event_id = p_event_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Событие (id=%) не найдено', p_event_id USING ERRCODE = 'P0002';
    END IF;

    IF v_status = 'CANCELLED' THEN
        RETURN;
    END IF;

    UPDATE event
    SET status = 'CANCELLED',
        cancelled_at = v_now
    WHERE event_id = p_event_id;

    FOR v_rec IN
        SELECT r.reservation_id, r.order_id, r.event_seat_id
        FROM reservation r
        JOIN event_seat es ON es.event_seat_id = r.event_seat_id
        WHERE es.event_id = p_event_id
          AND r.status = 'ACTIVE'
        FOR UPDATE OF r, es
    LOOP
        UPDATE reservation SET status = 'CANCELLED' WHERE reservation_id = v_rec.reservation_id;
        UPDATE event_seat SET status = 'FREE' WHERE event_seat_id = v_rec.event_seat_id;

        IF NOT EXISTS (
            SELECT 1 FROM reservation WHERE order_id = v_rec.order_id AND status = 'ACTIVE'
        ) THEN
            UPDATE customer_order SET status = 'CANCELLED'
            WHERE order_id = v_rec.order_id AND status = 'PENDING';
        END IF;
    END LOOP;

    FOR v_rec IN
        SELECT t.ticket_id, t.event_seat_id, t.price, p.payment_id
        FROM ticket t
        JOIN event_seat es ON es.event_seat_id = t.event_seat_id
        JOIN reservation r ON r.reservation_id = t.reservation_id
        JOIN payment p ON p.order_id = r.order_id AND p.status = 'SUCCEEDED'
        WHERE es.event_id = p_event_id
          AND t.status = 'ACTIVE'
        FOR UPDATE OF t, es
    LOOP
        UPDATE ticket SET status = 'REFUNDED' WHERE ticket_id = v_rec.ticket_id;
        UPDATE event_seat SET status = 'REFUNDED' WHERE event_seat_id = v_rec.event_seat_id;

        INSERT INTO refund (payment_id, ticket_id, reason, refund_percent, amount, status)
        VALUES (v_rec.payment_id, v_rec.ticket_id, 'EVENT_CANCELLED', 100, v_rec.price, 'PENDING');
    END LOOP;
END;
$$;

-- ----------------------------------------------------------------------------
-- 7. FR12: Установка / изменение базовой цены категории менеджером
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_set_price_rule(
    p_event_id    bigint,
    p_category_id bigint,
    p_scheme_id   bigint,
    p_base_price  numeric(10, 2)
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_now         timestamptz := now();
    v_next_ver    int;
    v_new_rule_id bigint;
BEGIN
    UPDATE price_rule
    SET valid_to = v_now
    WHERE event_id = p_event_id
      AND category_id = p_category_id
      AND valid_to IS NULL;

    SELECT COALESCE(max(version_no), 0) + 1 INTO v_next_ver
    FROM price_rule
    WHERE event_id = p_event_id
      AND category_id = p_category_id;

    INSERT INTO price_rule (event_id, category_id, scheme_id, version_no, base_price, valid_from)
    VALUES (p_event_id, p_category_id, p_scheme_id, v_next_ver, p_base_price, v_now)
    RETURNING rule_id INTO v_new_rule_id;

    CALL sp_recalculate_prices(p_event_id);

    RETURN v_new_rule_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 8. FR6: Фоновое снятие просроченных броней по истечении TTL (15 мин)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_expire_reservations()
LANGUAGE plpgsql
AS $$
DECLARE
    v_now timestamptz := now();
    v_rec record;
BEGIN
    FOR v_rec IN
        SELECT r.reservation_id, r.order_id, r.event_seat_id
        FROM reservation r
        WHERE r.status = 'ACTIVE'
          AND r.expires_at <= v_now
        ORDER BY r.reservation_id
        FOR UPDATE OF r SKIP LOCKED
    LOOP
        UPDATE reservation
        SET status = 'EXPIRED'
        WHERE reservation_id = v_rec.reservation_id;

        UPDATE event_seat
        SET status = 'FREE'
        WHERE event_seat_id = v_rec.event_seat_id
          AND status = 'HELD';

        IF NOT EXISTS (
            SELECT 1 FROM reservation
            WHERE order_id = v_rec.order_id AND status = 'ACTIVE'
        ) THEN
            UPDATE customer_order
            SET status = 'EXPIRED'
            WHERE order_id = v_rec.order_id AND status = 'PENDING';
        END IF;
    END LOOP;
END;
$$;

-- ----------------------------------------------------------------------------
-- 9. FR8 & FR9: Пересчёт динамических цен Системой по расписанию
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_recalculate_prices(p_only_event_id bigint DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_now         timestamptz := now();
    v_rec         record;
    v_total_seats int;
    v_taken_seats int;
    v_occupancy   numeric(5, 4);
    v_days_left   numeric(7, 4);
    v_k_demand    numeric(4, 3);
    v_k_time      numeric(4, 3);
    v_raw_factor  numeric;
    v_clamped     numeric;
    v_new_price   numeric(10, 2);
    v_curr_price  numeric(10, 2);
    v_curr_id     bigint;
BEGIN
    FOR v_rec IN
        SELECT pr.rule_id, pr.event_id, pr.category_id, pr.base_price,
               ps.scheme_id, ps.min_factor, ps.max_factor, e.starts_at
        FROM price_rule pr
        JOIN event e ON e.event_id = pr.event_id
        JOIN pricing_scheme ps ON ps.scheme_id = pr.scheme_id
        WHERE pr.valid_to IS NULL
          AND e.status = 'SCHEDULED'
          AND e.starts_at > v_now
          AND (p_only_event_id IS NULL OR pr.event_id = p_only_event_id)
        FOR UPDATE OF pr
    LOOP
        SELECT
            count(*),
            count(*) FILTER (WHERE es.status IN ('SOLD', 'HELD'))
        INTO v_total_seats, v_taken_seats
        FROM event_seat es
        JOIN seat s ON s.seat_id = es.seat_id
        WHERE es.event_id = v_rec.event_id
          AND s.category_id = v_rec.category_id;

        IF v_total_seats = 0 THEN
            CONTINUE;
        END IF;

        v_occupancy := round(v_taken_seats::numeric / v_total_seats::numeric, 4);
        v_days_left := GREATEST(0, round((EXTRACT(EPOCH FROM (v_rec.starts_at - v_now)) / 86400.0)::numeric, 4));

        SELECT k INTO v_k_demand
        FROM price_coef
        WHERE scheme_id = v_rec.scheme_id
          AND coef_type = 'DEMAND'
          AND v_occupancy >= range_from
          AND (range_to IS NULL OR v_occupancy < range_to)
        ORDER BY tier_no
        LIMIT 1;

        SELECT k INTO v_k_time
        FROM price_coef
        WHERE scheme_id = v_rec.scheme_id
          AND coef_type = 'TIME'
          AND v_days_left >= range_from
          AND (range_to IS NULL OR v_days_left < range_to)
        ORDER BY tier_no
        LIMIT 1;

        v_k_demand := COALESCE(v_k_demand, 1.000);
        v_k_time   := COALESCE(v_k_time, 1.000);

        v_raw_factor := v_k_demand * v_k_time;
        v_clamped    := LEAST(v_rec.max_factor, GREATEST(v_rec.min_factor, v_raw_factor));
        v_new_price  := round(v_rec.base_price * v_clamped, 2);

        SELECT price_id, price INTO v_curr_id, v_curr_price
        FROM price_history
        WHERE rule_id = v_rec.rule_id
          AND valid_to IS NULL
        FOR UPDATE;

        IF v_curr_id IS NULL OR v_curr_price <> v_new_price THEN
            IF v_curr_id IS NOT NULL THEN
                UPDATE price_history
                SET valid_to = v_now
                WHERE price_id = v_curr_id;
            END IF;

            INSERT INTO price_history (rule_id, occupancy, k_demand, k_time, price, valid_from)
            VALUES (v_rec.rule_id, v_occupancy, v_k_demand, v_k_time, v_new_price, v_now);
        END IF;
    END LOOP;
END;
$$;


-- ============================================================================
-- 04_views.sql
-- Представления: витрины мест/танцпола для покупателя и отчёты для менеджера
-- ============================================================================

-- 1. FR3: Витрина свободных мест с выбором конкретного места и актуальной ценой
CREATE OR REPLACE VIEW v_available_seats AS
SELECT
    e.event_id,
    e.title AS event_title,
    e.event_type,
    e.starts_at,
    v.name AS venue_name,
    v.city,
    h.name AS hall_name,
    sec.name AS sector_name,
    sc.code AS category_code,
    sc.name AS category_name,
    s.row_label,
    s.seat_number,
    es.event_seat_id,
    ph.price AS current_price
FROM event_seat es
JOIN event e ON e.event_id = es.event_id
JOIN hall h ON h.hall_id = e.hall_id
JOIN venue v ON v.venue_id = h.venue_id
JOIN seat s ON s.seat_id = es.seat_id
JOIN sector sec ON sec.sector_id = s.sector_id
JOIN seat_category sc ON sc.category_id = s.category_id
JOIN price_rule pr ON pr.event_id = e.event_id
                  AND pr.category_id = sc.category_id
                  AND pr.valid_to IS NULL
JOIN price_history ph ON ph.rule_id = pr.rule_id
                     AND ph.valid_to IS NULL
WHERE e.status = 'SCHEDULED'
  AND e.starts_at > now()
  AND sc.is_auto_assign = false
  AND es.status IN ('FREE', 'REFUNDED');

-- 2. FR3: Остаток билетов и актуальная цена на танцпол по событиям
CREATE OR REPLACE VIEW v_dancefloor_availability AS
SELECT
    e.event_id,
    e.title AS event_title,
    e.starts_at,
    v.name AS venue_name,
    h.name AS hall_name,
    sec.name AS sector_name,
    count(*) AS total_capacity,
    count(*) FILTER (WHERE es.status IN ('FREE', 'REFUNDED')) AS available_tickets,
    ph.price AS current_price
FROM event_seat es
JOIN event e ON e.event_id = es.event_id
JOIN hall h ON h.hall_id = e.hall_id
JOIN venue v ON v.venue_id = h.venue_id
JOIN seat s ON s.seat_id = es.seat_id
JOIN sector sec ON sec.sector_id = s.sector_id
JOIN seat_category sc ON sc.category_id = s.category_id
JOIN price_rule pr ON pr.event_id = e.event_id
                  AND pr.category_id = sc.category_id
                  AND pr.valid_to IS NULL
JOIN price_history ph ON ph.rule_id = pr.rule_id
                     AND ph.valid_to IS NULL
WHERE e.status = 'SCHEDULED'
  AND e.starts_at > now()
  AND sc.is_auto_assign = true
GROUP BY e.event_id, e.title, e.starts_at, v.name, h.name, sec.name, ph.price;

-- 3. FR10: Отчёт менеджера — продажи, заполняемость и чистая выручка по событиям
CREATE OR REPLACE VIEW v_report_event_sales AS
SELECT
    e.event_id,
    e.title AS event_title,
    e.event_type,
    e.status AS event_status,
    e.starts_at,
    v.name AS venue_name,
    h.name AS hall_name,
    count(es.event_seat_id) AS total_seats,
    count(es.event_seat_id) FILTER (WHERE es.status = 'SOLD') AS sold_seats,
    count(es.event_seat_id) FILTER (WHERE es.status = 'HELD') AS held_seats,
    count(es.event_seat_id) FILTER (WHERE es.status IN ('FREE', 'REFUNDED')) AS free_seats,
    round(
        100.0 * count(es.event_seat_id) FILTER (WHERE es.status = 'SOLD')
        / NULLIF(count(es.event_seat_id), 0),
        2
    ) AS sold_occupancy_pct,
    COALESCE(sum(t.price) FILTER (WHERE t.status = 'ACTIVE'), 0) AS active_tickets_revenue,
    COALESCE(sum(rf.amount) FILTER (WHERE rf.status <> 'FAILED'), 0) AS total_refunded_amount
FROM event e
JOIN hall h ON h.hall_id = e.hall_id
JOIN venue v ON v.venue_id = h.venue_id
LEFT JOIN event_seat es ON es.event_id = e.event_id
LEFT JOIN ticket t ON t.event_seat_id = es.event_seat_id AND t.status = 'ACTIVE'
LEFT JOIN refund rf ON rf.ticket_id = t.ticket_id
GROUP BY e.event_id, e.title, e.event_type, e.status, e.starts_at, v.name, h.name;


-- ============================================================================
-- 05_roles.sql
-- Ролевая модель по принципу минимальных привилегий (Раздел 2 ТЗ и NFR6)
-- ============================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_customer') THEN
        CREATE ROLE app_customer NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_manager') THEN
        CREATE ROLE app_manager NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_payment_gateway') THEN
        CREATE ROLE app_payment_gateway NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_system_worker') THEN
        CREATE ROLE app_system_worker NOLOGIN;
    END IF;
END
$$;

-- 1. Покупатель (app_customer)
GRANT SELECT ON venue, hall, sector, seat_category, seat, event, event_seat,
                price_rule, price_history, customer, customer_order,
                reservation, ticket, payment, refund,
                v_available_seats, v_dancefloor_availability
TO app_customer;

GRANT EXECUTE ON FUNCTION fn_reserve_seats(bigint, bigint[]),
                          fn_reserve_dancefloor(bigint, bigint, int),
                          fn_create_payment(bigint),
                          fn_refund_ticket(bigint, bigint)
TO app_customer;

GRANT EXECUTE ON PROCEDURE sp_cancel_reservation(bigint, bigint) TO app_customer;

-- 2. Менеджер (app_manager)
GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_manager;
GRANT INSERT, UPDATE ON venue, hall, sector, seat_category, seat,
                        event, pricing_scheme, price_coef, price_rule
TO app_manager;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_manager;

GRANT EXECUTE ON FUNCTION fn_set_price_rule(bigint, bigint, bigint, numeric) TO app_manager;
GRANT EXECUTE ON PROCEDURE sp_cancel_event(bigint),
                           sp_recalculate_prices(bigint)
TO app_manager;

-- 3. Платёжный шлюз (app_payment_gateway)
GRANT EXECUTE ON PROCEDURE sp_process_payment_callback(bigint, varchar, boolean)
TO app_payment_gateway;

-- 4. Система (app_system_worker)
GRANT SELECT ON event, event_seat, seat, price_rule, price_coef, pricing_scheme,
                price_history, reservation, customer_order
TO app_system_worker;
GRANT EXECUTE ON PROCEDURE sp_expire_reservations(),
                           sp_recalculate_prices(bigint)
TO app_system_worker;


-- ============================================================================
-- 06_test_and_seed.sql
-- Тестовые данные и проверка всех бизнес-сценариев из ТЗ
-- ============================================================================

INSERT INTO seat_category (code, name, is_auto_assign) VALUES
    ('STANDARD',   'Обычное', false),
    ('VIP',        'VIP',     false),
    ('DANCEFLOOR', 'Танцпол', true);

INSERT INTO pricing_scheme (name, version_no, min_factor, max_factor)
VALUES ('Базовая схема 2026', 1, 0.80, 2.00);

INSERT INTO price_coef (scheme_id, coef_type, tier_no, range_from, range_to, k) VALUES
    (1, 'DEMAND', 1, 0.0000, 0.5000, 1.000),
    (1, 'DEMAND', 2, 0.5000, 0.8000, 1.150),
    (1, 'DEMAND', 3, 0.8000, 0.9500, 1.300),
    (1, 'DEMAND', 4, 0.9500, NULL,   1.500),
    (1, 'TIME',   1, 30.0001, NULL,    0.900),
    (1, 'TIME',   2,  8.0000, 30.0001, 1.000),
    (1, 'TIME',   3,  3.0000,  8.0000, 1.100),
    (1, 'TIME',   4,  0.0000,  3.0000, 1.200);

INSERT INTO venue (name, city, address)
VALUES ('Крокус Сити Холл Тест', 'Москва', 'ул. Тестовая, д. 1');

INSERT INTO hall (venue_id, name)
VALUES (1, 'Большой зал');

INSERT INTO sector (hall_id, name) VALUES
    (1, 'Партер'),
    (1, 'VIP-ложа'),
    (1, 'Танцпол');

INSERT INTO seat (sector_id, category_id, row_label, seat_number)
SELECT 1, 1, '1', gs FROM generate_series(1, 10) AS gs;

INSERT INTO seat (sector_id, category_id, row_label, seat_number)
SELECT 2, 2, 'VIP', gs FROM generate_series(1, 4) AS gs;

INSERT INTO seat (sector_id, category_id, row_label, seat_number)
SELECT 3, 3, '-', gs FROM generate_series(1, 50) AS gs;

INSERT INTO event (hall_id, title, event_type, starts_at, ends_at)
VALUES (
    1,
    'Большой рок-концерт',
    'CONCERT',
    now() + interval '10 days',
    now() + interval '10 days 3 hours'
);

SELECT fn_set_price_rule(1, 1, 1, 3000.00);
SELECT fn_set_price_rule(1, 2, 1, 8000.00);
SELECT fn_set_price_rule(1, 3, 1, 2000.00);

INSERT INTO customer (full_name, email, phone) VALUES
    ('Иван Петров', 'ivan@example.com', '+79990001122'),
    ('Анна Смирнова', 'anna@example.com', '+79990003344');

SELECT fn_reserve_seats(1, ARRAY[1, 2]) AS order_id_after_seats;
SELECT fn_reserve_dancefloor(1, 1, 3) AS order_id_after_dancefloor;

DO $$
DECLARE
    v_pay_id bigint;
BEGIN
    v_pay_id := fn_create_payment(1);
    CALL sp_process_payment_callback(v_pay_id, 'gw_tx_001', true);
    CALL sp_process_payment_callback(v_pay_id, 'gw_tx_001', true);
END
$$;

SELECT fn_refund_ticket(1, 1) AS created_refund_id;
CALL sp_recalculate_prices(1);

SELECT * FROM v_report_event_sales;
SELECT * FROM v_dancefloor_availability;
SELECT ticket_id, event_seat_id, price, status, qr_code FROM ticket ORDER BY ticket_id;
SELECT refund_id, payment_id, ticket_id, reason, refund_percent, amount, status FROM refund;
