BEGIN;
SET LOCAL client_min_messages = notice;

CREATE TEMP TABLE lab6_test_results (
                                        test_number int PRIMARY KEY,
                                        scenario text NOT NULL,
                                        outcome text NOT NULL,
                                        error_code text,
                                        details text
) ON COMMIT DROP;

DO $check$
    DECLARE
        hours_id bigint;
        test_restaurant bigint;
        test_meal bigint;
        test_ingredient bigint;
        expired_recipe bigint;
        active_recipe bigint;
        test_order bigint;
        test_position bigint;
        first_modifier bigint;
        second_modifier bigint;
        conflicting_modifier bigint;
        forbidden_modifier bigint;
        modification_row bigint;
        batch_a bigint;
        batch_b bigint;
        overdue_batch bigint;
        loss_id bigint;
        grill_task bigint;
        assembly_task bigint;
        deviations jsonb;
        completion_event bigint;
        probe_order bigint;
        probe_position bigint;
        missing_id bigint;
        foreign_restaurant bigint;
        foreign_batch bigint;
        quarantined_batch bigint;
        test_case record;
        suffix text := txid_current()::text;
    BEGIN
        IF to_regprocedure('confirm_order(bigint)') IS NULL
            OR to_regprocedure('complete_kitchen_task(bigint,jsonb,jsonb)') IS NULL THEN
            RAISE EXCEPTION 'Сначала установи процедуры из lab6triggersAndProcedures.sql в текущей базе';
        END IF;
        INSERT INTO operating_hours (
            mon_is_closed, tue_is_closed, wed_is_closed, thu_is_closed,
            fri_is_closed, sat_is_closed, sun_is_closed
        )
        VALUES (true, true, true, true, true, true, true)
        RETURNING operating_hours_id INTO hours_id;

        INSERT INTO restaurants (restaurant_name, operating_hours_id, address)
        VALUES ('Проверка ЛР ' || suffix, hours_id, 'Проверка ЛР: адрес ' || suffix)
        RETURNING restaurant_id INTO test_restaurant;

        INSERT INTO meals (meal_name, category, price)
        VALUES ('Тестовое блюдо ' || suffix, 'Тест', 100)
        RETURNING meal_id INTO test_meal;

        INSERT INTO ingredients (ingredient_name, measure_unit)
        VALUES ('Тестовый ингредиент ' || suffix, 'г')
        RETURNING ingredient_id INTO test_ingredient;

        INSERT INTO recipes (meal_id, portion_size, start_date, end_date, responsible, status)
        VALUES (test_meal, 'Стандарт', CURRENT_DATE - 30, CURRENT_DATE - 1, 'Тест', 'ACTIVE')
        RETURNING recipe_id INTO expired_recipe;

        INSERT INTO recipes (meal_id, portion_size, start_date, responsible, status)
        VALUES (test_meal, 'Стандарт', CURRENT_DATE, 'Тест', 'ACTIVE')
        RETURNING recipe_id INTO active_recipe;

        INSERT INTO recipe_standarts (recipe_id, ingredient_id, standart_amount, start_date)
        VALUES (active_recipe, test_ingredient, 40, CURRENT_DATE);

        INSERT INTO orders (restaurant_id, order_date, order_time, status)
        VALUES (test_restaurant, CURRENT_DATE, LOCALTIME, 'CREATED')
        RETURNING order_id INTO test_order;

        INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
        VALUES (test_order, expired_recipe, 2, 100, 'QUEUED')
        RETURNING order_position_id INTO test_position;

        INSERT INTO modifiers (modifier_name, ingredient_id, amount, price)
        VALUES ('Дополнительные 5 г', test_ingredient, 5, 0)
        RETURNING modifier_id INTO first_modifier;

        INSERT INTO modifiers (modifier_name, price)
        VALUES ('Совместимая опция', 0)
        RETURNING modifier_id INTO second_modifier;

        INSERT INTO modifiers (modifier_name, price)
        VALUES ('Несовместимая опция', 0)
        RETURNING modifier_id INTO conflicting_modifier;

        INSERT INTO modifiers (modifier_name, price)
        VALUES ('Запрещённая опция', 0)
        RETURNING modifier_id INTO forbidden_modifier;

        SELECT unused.id INTO STRICT missing_id
        FROM generate_series(-1::bigint, -100::bigint, -1::bigint) AS unused(id)
        WHERE NOT EXISTS (SELECT 1 FROM orders WHERE order_id = unused.id)
          AND NOT EXISTS (SELECT 1 FROM kitchen_tasks WHERE kitchen_task_id = unused.id)
          AND NOT EXISTS (SELECT 1 FROM ingredient_batches WHERE ingredient_batch_id = unused.id)
        ORDER BY unused.id DESC
        LIMIT 1;

        -- Триггер 1. Разрешённая пара, замена модификатора и запрет для блюда.
        INSERT INTO modifier_meal_compatibility (modifier_id, meal_id)
        VALUES (first_modifier, test_meal), (second_modifier, test_meal), (conflicting_modifier, test_meal);

        INSERT INTO modifier_compatibility (first_modifier_id, second_modifier_id)
        VALUES (second_modifier, first_modifier);

        INSERT INTO order_position_modifications (order_position_id, modifier_id)
        VALUES (test_position, first_modifier);

        INSERT INTO order_position_modifications (order_position_id, modifier_id)
        VALUES (test_position, second_modifier)
        RETURNING order_position_modification_id INTO modification_row;

        UPDATE order_position_modifications
        SET modifier_id = second_modifier
        WHERE order_position_modification_id = modification_row;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome)
        VALUES (1, 'Разрешённая пара модификаторов сохраняется при INSERT и UPDATE', 'OK');

        BEGIN
            UPDATE order_position_modifications
            SET modifier_id = conflicting_modifier
            WHERE order_position_modification_id = modification_row;
            RAISE EXCEPTION 'Несовместимое изменение прошло';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'modifiers % and % are not compatible.%' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (2, 'Замена на несовместимый модификатор', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO order_position_modifications (order_position_id, modifier_id)
            VALUES (test_position, forbidden_modifier);
            RAISE EXCEPTION 'Запрещённый для блюда модификатор прошёл';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'modifier % is not compatible with meal %' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (3, 'Модификатор запрещён для блюда', 'OK', SQLSTATE, SQLERRM);
        END;


        -- Дополнительные отказы для триггера совместимости.
        BEGIN
            INSERT INTO order_position_modifications (order_position_id, modifier_id)
            VALUES (test_position, conflicting_modifier);
            RAISE EXCEPTION '20. Несовместимый модификатор прошёл INSERT';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'modifiers % and % are not compatible.%' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (20, 'Вставка несовместимого модификатора', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            UPDATE order_position_modifications
            SET modifier_id = forbidden_modifier
            WHERE order_position_modification_id = modification_row;
            RAISE EXCEPTION '21. Запрещённый для блюда модификатор прошёл UPDATE';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'modifier % is not compatible with meal %' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (21, 'Замена на запрещённый для блюда модификатор', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
            VALUES (test_order, expired_recipe, 1, 100, 'QUEUED')
            RETURNING order_position_id INTO probe_position;

            INSERT INTO order_position_modifications (order_position_id, modifier_id)
            VALUES (probe_position, first_modifier), (probe_position, conflicting_modifier);
            RAISE EXCEPTION '22. Пакет с несовместимой парой прошёл';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM IS DISTINCT FROM format('modifiers %s and %s are not compatible.',
                                               first_modifier, conflicting_modifier) THEN
                RAISE;
            END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (22, 'Пакетная вставка с несовместимой парой', 'OK', SQLSTATE, SQLERRM);
        END;

        IF EXISTS (SELECT 1 FROM order_position_modifications WHERE order_position_id = probe_position)
            OR (SELECT array_agg(modifier_id ORDER BY modifier_id)
                FROM order_position_modifications WHERE order_position_id = test_position)
               IS DISTINCT FROM ARRAY[first_modifier, second_modifier] THEN
            RAISE EXCEPTION 'Ошибочные операции изменили модификаторы заказа';
        END IF;

        -- Триггер 2. Вставка списания, изменение количества и перенос между партиями.
        INSERT INTO ingredient_batches (
            ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, best_before_date, status
        )
        VALUES (test_ingredient, test_restaurant, CURRENT_DATE - 3, 100, 100, CURRENT_DATE + 3, 'IN_STOCK')
        RETURNING ingredient_batch_id INTO batch_a;

        INSERT INTO ingredient_batches (
            ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, best_before_date, status
        )
        VALUES (test_ingredient, test_restaurant, CURRENT_DATE - 3, 40, 40, CURRENT_DATE + 3, 'IN_STOCK')
        RETURNING ingredient_batch_id INTO batch_b;

        INSERT INTO ingredient_batches (
            ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, best_before_date, status
        )
        VALUES (test_ingredient, test_restaurant, CURRENT_DATE - 3, 20, 20, CURRENT_DATE - 1, 'IN_STOCK')
        RETURNING ingredient_batch_id INTO overdue_batch;

        INSERT INTO decommissions (ingredient_batch_id, written_off_at, write_off_type, amount)
        VALUES (batch_b, LOCALTIMESTAMP, 'LOSS', 10)
        RETURNING decomission_id INTO loss_id;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 30 THEN
            RAISE EXCEPTION 'После INSERT ожидался остаток 30';
        END IF;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (4, 'Добавление списания', 'OK', 'Остаток партии изменился с 40 до 30 г');

        UPDATE decommissions SET amount = 15 WHERE decomission_id = loss_id;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 25 THEN
            RAISE EXCEPTION 'После изменения количества ожидался остаток 25';
        END IF;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (5, 'Изменение количества списания', 'OK', 'Остаток партии изменился с 30 до 25 г');

        UPDATE decommissions SET ingredient_batch_id = batch_a WHERE decomission_id = loss_id;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 85
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 40 THEN
            RAISE EXCEPTION 'После переноса ожидались остатки 85 и 40';
        END IF;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (6, 'Перенос списания в другую партию', 'OK', 'Остатки составили 85 и 40 г');

        BEGIN
            UPDATE decommissions SET amount = -1 WHERE decomission_id = loss_id;
            RAISE EXCEPTION 'Отрицательное списание прошло';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'quantity to write off%' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (7, 'Отрицательное количество при UPDATE', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO decommissions (ingredient_batch_id, written_off_at, write_off_type, amount)
            VALUES (batch_b, LOCALTIMESTAMP, 'LOSS', 41);
            RAISE EXCEPTION '8. Списание сверх остатка прошло';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'quantity to write off (41) is too large for batch %, available 40' THEN
                RAISE;
            END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (8, 'Списание 41 г при остатке 40 г', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO decommissions (ingredient_batch_id, written_off_at, write_off_type, amount)
            VALUES (overdue_batch, LOCALTIMESTAMP, 'LOSS', 1);
            RAISE EXCEPTION '9. Списание просроченной партии прошло';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'batch % is already overdue' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (9, 'Прямое списание просроченной партии', 'OK', SQLSTATE, SQLERRM);
        END;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 85
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 40
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = overdue_batch) IS DISTINCT FROM 20 THEN
            RAISE EXCEPTION 'Отклонённые списания изменили остатки';
        END IF;

        -- Отказы при прямой вставке и изменении списаний.
        FOR test_case IN
            SELECT *
            FROM (VALUES
                      (23, 'Прямое списание с нулевым количеством', batch_b, 0,
                       'P0001', 'quantity to write off (0)%'),
                      (24, 'Прямое списание без количества', batch_b, NULL::int,
                       '23502', NULL),
                      (25, 'Прямое списание несуществующей партии', missing_id, 1,
                       '23503', NULL)
                 ) AS cases(test_number, scenario, batch_id, amount, error_code, message_pattern)
            ORDER BY test_number
            LOOP
                BEGIN
                    INSERT INTO decommissions (ingredient_batch_id, written_off_at, write_off_type, amount)
                    VALUES (test_case.batch_id, LOCALTIMESTAMP, 'LOSS', test_case.amount);
                    RAISE EXCEPTION 'Тест % пропустил ошибочное списание', test_case.test_number;
                EXCEPTION WHEN OTHERS THEN
                    IF SQLSTATE <> test_case.error_code
                        OR (test_case.message_pattern IS NOT NULL AND SQLERRM NOT LIKE test_case.message_pattern) THEN
                        RAISE;
                    END IF;
                    INSERT INTO pg_temp.lab6_test_results
                    VALUES (test_case.test_number, test_case.scenario, 'OK', SQLSTATE, SQLERRM);
                END;
            END LOOP;

        BEGIN
            UPDATE decommissions SET ingredient_batch_id = batch_b, amount = 41
            WHERE decomission_id = loss_id;
            RAISE EXCEPTION '26. Списание перенеслось в партию с недостаточным остатком';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'quantity to write off (41) is too large for batch %, available 40' THEN
                RAISE;
            END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (26, 'Перенос списания в партию с недостаточным остатком', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            UPDATE decommissions SET written_off_at = (CURRENT_DATE + 4)::timestamp
            WHERE decomission_id = loss_id;
            RAISE EXCEPTION '27. UPDATE пропустил дату списания за сроком годности';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'batch % is already overdue' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (27, 'Изменение даты списания на дату после срока годности', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO decommissions (ingredient_batch_id, written_off_at, write_off_type, amount)
            VALUES (batch_a, LOCALTIMESTAMP, 'LOSS', 1), (batch_b, LOCALTIMESTAMP, 'LOSS', 41);
            RAISE EXCEPTION '28. Многострочное списание с нехваткой партии прошло';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'quantity to write off (41) is too large for batch %, available 40' THEN
                RAISE;
            END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (28, 'Откат пакетного списания при ошибке во второй строке', 'OK', SQLSTATE, SQLERRM);
        END;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 85
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 40
            OR (SELECT count(*) FROM decommissions WHERE ingredient_batch_id IN (batch_a, batch_b, overdue_batch)) <> 1
            OR NOT EXISTS (
                SELECT 1 FROM decommissions WHERE decomission_id = loss_id
                                              AND ingredient_batch_id = batch_a AND amount = 15 AND written_off_at = LOCALTIMESTAMP
            ) THEN
            RAISE EXCEPTION 'Ошибочные списания изменили исходную запись или остатки';
        END IF;

        -- Процедура 1. Используем ранее созданный заказ с устаревшей версией рецепта.
        CALL confirm_order(test_order);

        IF (SELECT recipe_id FROM order_positions WHERE order_position_id = test_position) IS DISTINCT FROM active_recipe
            OR (SELECT status FROM orders WHERE order_id = test_order) IS DISTINCT FROM 'COOKING'
            OR (SELECT array_agg(station_name ORDER BY operation_no)
                FROM kitchen_tasks WHERE order_position_id = test_position AND status = 'QUEUED')
               IS DISTINCT FROM ARRAY['Гриль', 'Сборка']::varchar[] THEN
            RAISE EXCEPTION 'Ожидались действующая рецептура, статус COOKING и два задания в порядке Гриль → Сборка';
        END IF;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (10, 'Передача заказа на кухню', 'OK', 'Выбрана действующая рецептура. Созданы задания Гриль и Сборка');

        BEGIN
            CALL confirm_order(test_order);
            RAISE EXCEPTION 'Повторная передача заказа прошла';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'order % cannot be transferred to kitchen from status COOKING.%' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (11, 'Повторная передача заказа', 'OK', SQLSTATE, SQLERRM);
        END;


        -- Недопустимые заказы и позиции.
        BEGIN
            CALL confirm_order(missing_id);
            RAISE EXCEPTION '29. Передача несуществующего заказа прошла';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'there is no positions in order %'
                AND SQLERRM NOT ILIKE '%order%not found%'
                AND SQLERRM NOT ILIKE '%заказ%не найден%' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (29, 'Передача несуществующего заказа', 'OK', SQLSTATE, SQLERRM);
        END;

        FOR test_case IN
            SELECT *
            FROM (VALUES
                      (30, 'Передача отменённого заказа', 'CANCELLED', 'QUEUED',
                       'order % cannot be transferred to kitchen from status CANCELLED.%'),
                      (31, 'Передача заказа без позиций', 'CREATED', NULL,
                       'there is no positions in order %'),
                      (32, 'Передача заказа только с отменённой позицией', 'CREATED', 'CANCELLED',
                       'there is no positions in order %')
                 ) AS cases(test_number, scenario, order_status, position_status, message_pattern)
            ORDER BY test_number
            LOOP
                BEGIN
                    INSERT INTO orders (restaurant_id, order_date, order_time, status)
                    VALUES (test_restaurant, CURRENT_DATE, LOCALTIME, test_case.order_status)
                    RETURNING order_id INTO probe_order;

                    IF test_case.position_status IS NOT NULL THEN
                        INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
                        VALUES (probe_order, active_recipe, 1, 100, test_case.position_status);
                    END IF;

                    CALL confirm_order(probe_order);
                    RAISE EXCEPTION 'Тест % пропустил заказ', test_case.test_number;
                EXCEPTION WHEN raise_exception THEN
                    IF SQLERRM NOT LIKE test_case.message_pattern THEN RAISE; END IF;
                    INSERT INTO pg_temp.lab6_test_results
                    VALUES (test_case.test_number, test_case.scenario, 'OK', SQLSTATE, SQLERRM);
                END;
            END LOOP;

        BEGIN
            UPDATE orders SET status = 'CREATED' WHERE order_id = test_order;
            CALL confirm_order(test_order);
            RAISE EXCEPTION '33. Для уже переданной позиции созданы задания';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'position % is already at kitchen or unavailable to transfer.' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (33, 'Передача позиции с уже созданными заданиями', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            INSERT INTO orders (restaurant_id, order_date, order_time, status)
            VALUES (test_restaurant, CURRENT_DATE, LOCALTIME, 'CREATED')
            RETURNING order_id INTO probe_order;

            INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
            VALUES (probe_order, active_recipe, 1, 100, 'QUEUED')
            RETURNING order_position_id INTO probe_position;

            INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
            VALUES (probe_order, active_recipe, 1, 100, 'COOKING');

            CALL confirm_order(probe_order);
            RAISE EXCEPTION '34. Заказ с недоступной второй позицией прошёл';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'position % is already at kitchen or unavailable to transfer.' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (34, 'Откат передачи заказа при ошибке второй позиции', 'OK', SQLSTATE, SQLERRM);
        END;

        IF EXISTS (SELECT 1 FROM kitchen_tasks WHERE order_position_id = probe_position)
            OR (SELECT status FROM orders WHERE order_id = test_order) IS DISTINCT FROM 'COOKING'
            OR (SELECT count(*) FROM kitchen_tasks WHERE order_position_id = test_position) <> 2 THEN
            RAISE EXCEPTION 'Отклонённая передача оставила частичные изменения';
        END IF;

        -- Процедура 2. Начало выполнения имитируется изменением статуса.
        SELECT kitchen_task_id INTO STRICT grill_task
        FROM kitchen_tasks WHERE order_position_id = test_position AND operation_no = 1;

        SELECT kitchen_task_id INTO STRICT assembly_task
        FROM kitchen_tasks WHERE order_position_id = test_position AND operation_no = 2;

        BEGIN
            CALL complete_kitchen_task(grill_task, '[]'::jsonb, deviations);
            RAISE EXCEPTION 'Задание в статусе QUEUED завершилось';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'kitchen task % cannot be completed from status QUEUED' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (12, 'Завершение задания в статусе QUEUED', 'OK', SQLSTATE, SQLERRM);
        END;

        BEGIN
            UPDATE kitchen_tasks SET status = 'EXECUTING' WHERE kitchen_task_id = assembly_task;
            CALL complete_kitchen_task(assembly_task, '[]'::jsonb, deviations);
            RAISE EXCEPTION 'Сборка завершилась до гриля';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'kitchen task % has unfinished preceding operations' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (13, 'Завершение Сборки до Гриля', 'OK', SQLSTATE, SQLERRM);
        END;

        UPDATE kitchen_tasks SET status = 'EXECUTING' WHERE kitchen_task_id = grill_task;

        BEGIN
            CALL complete_kitchen_task(grill_task, jsonb_build_array(
                    jsonb_build_object('ingredient_batch_id', batch_a, 'amount', 10),
                    jsonb_build_object('ingredient_batch_id', batch_b, 'amount', 41)
                                                   ), deviations);
            RAISE EXCEPTION 'Задание завершилось при нехватке второй партии';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'cannot use batch %: status %, requested 41, remaining 40' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (14, 'Откат завершения при нехватке второй партии', 'OK', SQLSTATE, SQLERRM);
        END;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 85
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 40
            OR EXISTS (SELECT 1 FROM kitchen_task_events WHERE kitchen_task_id = grill_task)
            OR (SELECT status FROM kitchen_tasks WHERE kitchen_task_id = grill_task) IS DISTINCT FROM 'EXECUTING' THEN
            RAISE EXCEPTION 'Ошибка при завершении оставила частичные изменения';
        END IF;

        BEGIN
            CALL complete_kitchen_task(grill_task, jsonb_build_array(
                    jsonb_build_object('ingredient_batch_id', overdue_batch, 'amount', 1)
                                                   ), deviations);
            RAISE EXCEPTION 'Просроченная партия прошла проверку';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'batch % is already overdue' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (15, 'Завершение задания с просроченной партией', 'OK', SQLSTATE, SQLERRM);
        END;

        -- Дополнительные некорректные входы процедуры завершения.
        INSERT INTO restaurants (restaurant_name, operating_hours_id, address)
        VALUES ('Другой ресторан ЛР ' || suffix, hours_id, 'Другой ресторан ЛР: адрес ' || suffix)
        RETURNING restaurant_id INTO foreign_restaurant;

        INSERT INTO ingredient_batches (
            ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, best_before_date, status
        )
        VALUES (test_ingredient, foreign_restaurant, CURRENT_DATE - 1, 20, 20, CURRENT_DATE + 3, 'IN_STOCK')
        RETURNING ingredient_batch_id INTO foreign_batch;

        INSERT INTO ingredient_batches (
            ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, best_before_date, status
        )
        VALUES (test_ingredient, test_restaurant, CURRENT_DATE - 1, 20, 20, CURRENT_DATE + 3, 'QUARANTINE')
        RETURNING ingredient_batch_id INTO quarantined_batch;

        FOR test_case IN
            SELECT *
            FROM (VALUES
                      (35, 'Несуществующее кухонное задание', missing_id, '[]'::jsonb,
                       'P0001', 'kitchen task % does not exist'),
                      (36, 'SQL NULL вместо перечня партий', grill_task, NULL::jsonb,
                       'P0001', 'batches must be a JSON array'),
                      (37, 'JSON-объект вместо массива', grill_task, '{}'::jsonb,
                       'P0001', 'batches must be a JSON array'),
                      (38, 'Число вместо объекта внутри массива', grill_task, '[1]'::jsonb,
                       '22023', NULL),
                      (39, 'В объекте пропущено количество', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', batch_a)),
                       'P0001', 'each batch requires a positive ingredient_batch_id and amount'),
                      (40, 'Нулевое количество в перечне партий', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', batch_a, 'amount', 0)),
                       'P0001', 'each batch requires a positive ingredient_batch_id and amount'),
                      (41, 'Отрицательное количество в перечне партий', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', batch_a, 'amount', -2)),
                       'P0001', 'each batch requires a positive ingredient_batch_id and amount'),
                      (42, 'В объекте пропущен ID партии', grill_task, '[{"amount":1}]'::jsonb,
                       'P0001', 'each batch requires a positive ingredient_batch_id and amount'),
                      (43, 'Дробное количество вместо целого', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', batch_a, 'amount', 1.5)),
                       '22P02', NULL),
                      (44, 'Партия другого ресторана', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', foreign_batch, 'amount', 1)),
                       'P0001', 'batch % is unavailable in restaurant %'),
                      (45, 'Партия в карантине', grill_task,
                       jsonb_build_array(jsonb_build_object('ingredient_batch_id', quarantined_batch, 'amount', 1)),
                       'P0001', 'cannot use batch %: status QUARANTINE%'),
                      (46, 'Одна партия передана дважды, сумма превышает остаток', grill_task,
                       jsonb_build_array(
                               jsonb_build_object('ingredient_batch_id', batch_b, 'amount', 20),
                               jsonb_build_object('ingredient_batch_id', batch_b, 'amount', 21)
                       ),
                       'P0001', 'cannot use batch %: status %, requested 41, remaining 40')
                 ) AS cases(test_number, scenario, task_id, batches, error_code, message_pattern)
            ORDER BY test_number
            LOOP
                BEGIN
                    CALL complete_kitchen_task(test_case.task_id, test_case.batches, deviations);
                    RAISE EXCEPTION 'Тест % пропустил ошибочное завершение', test_case.test_number;
                EXCEPTION WHEN OTHERS THEN
                    IF SQLSTATE <> test_case.error_code
                        OR (test_case.message_pattern IS NOT NULL AND SQLERRM NOT LIKE test_case.message_pattern) THEN
                        RAISE;
                    END IF;
                    INSERT INTO pg_temp.lab6_test_results
                    VALUES (test_case.test_number, test_case.scenario, 'OK', SQLSTATE, SQLERRM);
                END;
            END LOOP;

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 85
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 40
            OR EXISTS (
                SELECT 1 FROM ingredient_batches
                WHERE ingredient_batch_id IN (overdue_batch, foreign_batch, quarantined_batch) AND qty_remain <> 20
            )
            OR EXISTS (SELECT 1 FROM kitchen_task_events WHERE kitchen_task_id IN (grill_task, assembly_task))
            OR (SELECT status FROM kitchen_tasks WHERE kitchen_task_id = grill_task) IS DISTINCT FROM 'EXECUTING'
            OR (SELECT finish_time FROM kitchen_tasks WHERE kitchen_task_id = grill_task) IS NOT NULL THEN
            RAISE EXCEPTION 'Отклонённые вызовы завершения изменили остатки, события или задание';
        END IF;

        CALL complete_kitchen_task(grill_task, jsonb_build_array(
                jsonb_build_object('ingredient_batch_id', batch_a, 'amount', 60),
                jsonb_build_object('ingredient_batch_id', batch_b, 'amount', 32)
                                               ), deviations);

        IF deviations IS DISTINCT FROM jsonb_build_array(jsonb_build_object(
                'ingredient_id', test_ingredient, 'normative_amount', 90, 'actual_amount', 92, 'deviation', 2
                                                         )) THEN
            RAISE EXCEPTION 'Ожидались норма 90, факт 92 и отклонение +2. Получено %', deviations;
        END IF;

        SELECT e.kitchen_task_event_id INTO STRICT completion_event
        FROM kitchen_task_events AS e
                 JOIN kitchen_tasks AS kt ON kt.kitchen_task_id = e.kitchen_task_id
        WHERE kt.kitchen_task_id = grill_task
          AND kt.status = 'COMPLETED'
          AND kt.finish_time = e.event_at
          AND e.status = 'SUCCESS'
          AND e.previous_state = 'EXECUTING'
          AND e.new_state = 'COMPLETED';

        IF (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_a) IS DISTINCT FROM 25
            OR (SELECT qty_remain FROM ingredient_batches WHERE ingredient_batch_id = batch_b) IS DISTINCT FROM 8
            OR (SELECT count(*) FROM decommissions
                WHERE kitchen_task_event_id = completion_event AND write_off_type = 'PRODUCTION') <> 2 THEN
            RAISE EXCEPTION 'Ожидались остатки 25 и 8 и два производственных списания';
        END IF;

        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (16, 'Успешное завершение Гриля', 'OK', 'Норма 90 г, факт 92 г, отклонение +2 г. Остатки 25 и 8 г');

        BEGIN
            CALL complete_kitchen_task(grill_task, '[]'::jsonb, deviations);
            RAISE EXCEPTION 'Задание завершилось повторно';
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'kitchen task % cannot be completed from status COMPLETED' THEN RAISE; END IF;
            INSERT INTO pg_temp.lab6_test_results
            VALUES (17, 'Повторное завершение задания', 'OK', SQLSTATE, SQLERRM);
        END;

        UPDATE kitchen_tasks SET status = 'EXECUTING' WHERE kitchen_task_id = assembly_task;
        CALL complete_kitchen_task(assembly_task, '[]'::jsonb, deviations);

        IF deviations IS DISTINCT FROM '[]'::jsonb
            OR (SELECT status FROM kitchen_tasks WHERE kitchen_task_id = assembly_task) IS DISTINCT FROM 'COMPLETED' THEN
            RAISE EXCEPTION 'Вторая операция без списаний должна завершиться с пустым результатом';
        END IF;


        INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
        VALUES (18, 'Завершение Сборки после Гриля', 'OK', 'Сборка без списаний вернула пустой результат');

        -- Изменения этой проверки отменяются в обеих ветках EXCEPTION.
        BEGIN
            UPDATE recipes SET status = 'INACTIVE' WHERE recipe_id = active_recipe;

            INSERT INTO orders (restaurant_id, order_date, order_time, status)
            VALUES (test_restaurant, CURRENT_DATE, LOCALTIME, 'CREATED')
            RETURNING order_id INTO probe_order;

            INSERT INTO order_positions (order_id, recipe_id, qty, price, status)
            VALUES (probe_order, expired_recipe, 1, 100, 'QUEUED');

            CALL confirm_order(probe_order);
            RAISE SQLSTATE 'PZ001' USING MESSAGE = 'Заказ без действующей рецептуры был принят';
        EXCEPTION
            WHEN SQLSTATE 'PZ001' THEN
                INSERT INTO pg_temp.lab6_test_results (test_number, scenario, outcome, details)
                VALUES (19, 'Заказ без действующей рецептуры', 'FAIL',
                        'confirm_order создала задания без действующей рецептуры');
                RAISE WARNING '19. confirm_order пропустила заказ без действующей рецептуры';
            WHEN raise_exception THEN
                IF SQLERRM NOT ILIKE '%рецептур%' AND SQLERRM NOT ILIKE '%recipe%' THEN RAISE; END IF;
                INSERT INTO pg_temp.lab6_test_results
                VALUES (19, 'Заказ без действующей рецептуры', 'OK', SQLSTATE, SQLERRM);
        END;
    END;
$check$;

-- Результаты всех проверок и сообщения ожидаемых ошибок.
SELECT test_number AS "Тест",
       scenario AS "Проверка",
       outcome AS "Результат",
       error_code AS "SQLSTATE",
       concat_ws(' — ',
                 CASE
                     WHEN outcome = 'FAIL' THEN 'Ошибка проверки'
                     WHEN error_code IS NOT NULL THEN 'Ожидаемая ошибка'
                     ELSE 'Без ошибки'
                     END,
                 NULLIF(details, '')
       ) AS "Сообщение"
FROM pg_temp.lab6_test_results
ORDER BY test_number;

-- Созданные задания и фактический расход до отката.
SELECT o.order_id, kt.kitchen_task_id, kt.station_name, kt.status,
       COALESCE(SUM(d.amount), 0) AS actual_amount
FROM restaurants AS r
         JOIN orders AS o ON o.restaurant_id = r.restaurant_id
         JOIN order_positions AS op ON op.order_id = o.order_id
         JOIN kitchen_tasks AS kt ON kt.order_position_id = op.order_position_id
         LEFT JOIN kitchen_task_events AS e ON e.kitchen_task_id = kt.kitchen_task_id
         LEFT JOIN decommissions AS d
                   ON d.kitchen_task_event_id = e.kitchen_task_event_id
                       AND d.write_off_type = 'PRODUCTION'
WHERE r.address = 'Проверка ЛР: адрес ' || txid_current()::text
GROUP BY o.order_id, kt.kitchen_task_id, kt.operation_no, kt.station_name, kt.status
ORDER BY kt.operation_no;

-- Остатки тестовых партий после всех успешных операций.
SELECT ib.ingredient_batch_id, ib.qty_original, ib.qty_remain, ib.best_before_date
FROM ingredient_batches AS ib
         JOIN restaurants AS r ON r.restaurant_id = ib.restaurant_id
WHERE r.address = 'Проверка ЛР: адрес ' || txid_current()::text
ORDER BY ib.ingredient_batch_id;

ROLLBACK;