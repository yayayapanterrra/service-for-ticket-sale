

BEGIN;

-- убрать общий EXECUTE через PUBLIC у девяти основных объектов.
-- Явные привилегии, ранее назначенные ролям в скрипте разработчика,
-- не затрагиваются.

REVOKE EXECUTE ON FUNCTION public.fn_create_payment(bigint)
    FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION public.fn_refund_ticket(bigint, bigint)
    FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION public.fn_reserve_dancefloor(bigint, bigint, integer)
    FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION public.fn_reserve_seats(bigint, bigint[])
    FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION public.fn_set_price_rule(bigint, bigint, bigint, numeric)
    FROM PUBLIC;

REVOKE EXECUTE ON PROCEDURE public.sp_cancel_event(bigint)
    FROM PUBLIC;

REVOKE EXECUTE ON PROCEDURE public.sp_expire_reservations()
    FROM PUBLIC;

REVOKE EXECUTE ON PROCEDURE public.sp_process_payment_callback(bigint, character varying, boolean)
    FROM PUBLIC;

REVOKE EXECUTE ON PROCEDURE public.sp_recalculate_prices(bigint)
    FROM PUBLIC;

-- закрыть PUBLIC и на трёх оставшихся прикладных объектах.

REVOKE EXECUTE ON FUNCTION public.fn_get_current_seat_price(bigint)
    FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION public.fn_get_or_create_pending_order(bigint)
    FROM PUBLIC;

REVOKE EXECUTE ON PROCEDURE public.sp_cancel_reservation(bigint, bigint)
    FROM PUBLIC;

-- Шаг DBA № 3: явно выдать покупателю доступ к двум функциям,
-- которые до исправления полагались на стандартный EXECUTE через PUBLIC.
-- Для sp_cancel_reservation и остальных объектов явные GRANT уже заданы
-- исходным скриптом разработчика, поэтому повторять их здесь не нужно.

GRANT EXECUTE ON FUNCTION public.fn_get_current_seat_price(bigint)
    TO app_customer;

GRANT EXECUTE ON FUNCTION public.fn_get_or_create_pending_order(bigint)
    TO app_customer;

COMMIT;

