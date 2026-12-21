CREATE OR REPLACE FUNCTION check_modifier()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_meal_id BIGINT;
    old_row_id BIGINT;
    conflicting_id BIGINT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        old_row_id := OLD.order_position_modification_id;
    END IF;

    SELECT r.meal_id INTO v_meal_id
    FROM order_positions op
    JOIN recipes r ON r.recipe_id = op.recipe_id
    WHERE op.order_position_id = NEW.order_position_id;

    IF NOT EXISTS (
        SELECT 1
        FROM modifier_meal_compatibility mmc
        WHERE mmc.meal_id = v_meal_id
        AND mmc.modifier_id = NEW.modifier_id
    ) THEN RAISE EXCEPTION 'modifier % is not compatible with meal %.', NEW.modifier_id, v_meal_id;
    END IF;

    SELECT opm.modifier_id INTO conflicting_id
    FROM order_position_modifications opm
    WHERE opm.order_position_id = NEW.order_position_id
    AND opm.order_position_modification_id IS DISTINCT FROM old_row_id
    AND NOT EXISTS (
        SELECT 1
        FROM modifier_compatibility mc
        WHERE mc.first_modifier_id = opm.modifier_id AND mc.second_modifier_id = NEW.modifier_id
        OR mc.second_modifier_id = opm.modifier_id AND mc.first_modifier_id = NEW.modifier_id
    )
    LIMIT 1;

    IF conflicting_id IS NOT NULL THEN
        RAISE EXCEPTION 'modifiers % and % are not compatible.', conflicting_id, NEW.modifier_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER check_modifier_trigger
BEFORE INSERT OR UPDATE ON order_position_modifications
FOR EACH ROW EXECUTE FUNCTION check_modifier();



CREATE OR REPLACE FUNCTION check_decommission()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    old_batch_id bigint;
    available_qty bigint;
    best_before date;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        old_batch_id := OLD.ingredient_batch_id;
    END IF;

    PERFORM ingredient_batch_id
    FROM ingredient_batches
    WHERE ingredient_batch_id IN (old_batch_id, NEW.ingredient_batch_id)
    ORDER BY ingredient_batch_id
    FOR NO KEY UPDATE;

    SELECT qty_remain, best_before_date
    INTO available_qty, best_before
    FROM ingredient_batches
    WHERE ingredient_batch_id = NEW.ingredient_batch_id;

    IF old_batch_id = NEW.ingredient_batch_id THEN
        available_qty := available_qty + OLD.amount;
    END IF;

    IF NEW.written_off_at::date > best_before THEN
        RAISE EXCEPTION 'batch % is already overdue', NEW.ingredient_batch_id;
    END IF;

    IF NEW.amount <= 0 OR NEW.amount > available_qty THEN
        RAISE EXCEPTION 'quantity to write off (%) is too large for batch %, available %',
            NEW.amount, NEW.ingredient_batch_id, available_qty;
    END IF;

    IF old_batch_id <> NEW.ingredient_batch_id THEN
        UPDATE ingredient_batches
        SET qty_remain = qty_remain + OLD.amount
        WHERE ingredient_batch_id = old_batch_id;
    END IF;

    UPDATE ingredient_batches
    SET qty_remain = available_qty - NEW.amount
    WHERE ingredient_batch_id = NEW.ingredient_batch_id;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER check_decommission_trigger
BEFORE INSERT OR UPDATE ON decommissions
FOR EACH ROW EXECUTE FUNCTION check_decommission();




CREATE OR REPLACE PROCEDURE confirm_order(o_id bigint)
LANGUAGE plpgsql
AS $$
DECLARE
    position_row order_positions%ROWTYPE;
    v_restaurant_id bigint;
    v_order_status orders.status%TYPE;
    v_meal_id bigint;
    v_portion_size recipes.portion_size%TYPE;
    v_recipe_id bigint;
    v_assigned_at timestamp;
BEGIN
    SELECT o.restaurant_id, o.status
    INTO v_restaurant_id, v_order_status
    FROM orders AS o
    WHERE o.order_id = o_id
    FOR UPDATE;


    IF v_order_status <> 'CREATED' THEN
        RAISE EXCEPTION 'order % cannot be transferred to kitchen from status %.', o_id, v_order_status;
    END IF;

    v_assigned_at := clock_timestamp();

    FOR position_row IN
        SELECT op.*
        FROM order_positions AS op
        WHERE op.order_id = o_id
          AND op.status <> 'CANCELLED'
        ORDER BY op.order_position_id
        FOR UPDATE
    LOOP
        IF position_row.status <> 'QUEUED' OR EXISTS (
            SELECT 1
            FROM kitchen_tasks AS kt
            WHERE kt.order_position_id = position_row.order_position_id
        ) THEN
            RAISE EXCEPTION 'position % is already at kitchen or unavailable to transfer.',
                position_row.order_position_id;
        END IF;

        SELECT r.meal_id, r.portion_size
        INTO v_meal_id, v_portion_size
        FROM recipes AS r
        WHERE r.recipe_id = position_row.recipe_id;

        SELECT r.recipe_id
        INTO v_recipe_id
        FROM recipes AS r
        WHERE r.meal_id = v_meal_id
          AND r.portion_size = v_portion_size
          AND r.status = 'ACTIVE'
          AND r.start_date <= v_assigned_at::date
          AND (r.end_date IS NULL OR r.end_date >= v_assigned_at::date)
        ORDER BY r.start_date DESC, r.recipe_id DESC
        LIMIT 1;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'no active recipe for order position % (meal %, portion size %)',
                position_row.order_position_id, v_meal_id, v_portion_size;
        END IF;

        INSERT INTO kitchen_tasks (
            restaurant_id, order_position_id, station_name, operation_no,
            assignation_time, due_at, status
        )
        SELECT v_restaurant_id, position_row.order_position_id, step.station_name, step.operation_no,
               v_assigned_at,
               v_assigned_at + step.operation_no * INTERVAL '12 minutes',
               'QUEUED'
        FROM (VALUES (1, 'Гриль'), (2, 'Сборка')) AS step(operation_no, station_name)
        ORDER BY step.operation_no;

        UPDATE order_positions AS op
        SET recipe_id = v_recipe_id
        WHERE op.order_position_id = position_row.order_position_id
          AND op.recipe_id <> v_recipe_id;
    END LOOP;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'there is no positions in order % for transferring to kitchen', o_id;
    END IF;

    UPDATE orders AS o
    SET status = 'COOKING'
    WHERE o.order_id = o_id;
END;
$$;



CREATE OR REPLACE PROCEDURE complete_kitchen_task(
    p_task_id bigint,
    p_batches jsonb,
    INOUT p_deviations jsonb DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_task kitchen_tasks%ROWTYPE;
    v_position order_positions%ROWTYPE;
    v_batch record;
    v_batch_status ingredient_batches.status%TYPE;
    v_available ingredient_batches.qty_remain%TYPE;
    v_event_id bigint;
    v_finished_at timestamp;
BEGIN
    SELECT kt.* INTO v_task
    FROM kitchen_tasks AS kt
    WHERE kt.kitchen_task_id = p_task_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'kitchen task % does not exist', p_task_id;
    END IF;

    IF v_task.status <> 'EXECUTING' THEN
        RAISE EXCEPTION 'kitchen task % cannot be completed from status %', p_task_id, v_task.status;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM kitchen_tasks AS previous_task
        WHERE previous_task.order_position_id = v_task.order_position_id
          AND previous_task.operation_no < v_task.operation_no
          AND previous_task.status <> 'COMPLETED'
    ) THEN
        RAISE EXCEPTION 'kitchen task % has unfinished preceding operations', p_task_id;
    END IF;

    IF jsonb_typeof(p_batches) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'batches must be a JSON array';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_batches) AS b(ingredient_batch_id bigint, amount int)
        WHERE b.ingredient_batch_id IS NULL OR b.ingredient_batch_id <= 0
           OR b.amount IS NULL OR b.amount <= 0
    ) THEN
        RAISE EXCEPTION 'each batch requires a positive ingredient_batch_id and amount';
    END IF;

    SELECT op.* INTO v_position
    FROM order_positions AS op
    WHERE op.order_position_id = v_task.order_position_id;

    v_finished_at := clock_timestamp();

    INSERT INTO kitchen_task_events (
        kitchen_task_id, status, responsible, event_at, previous_state, new_state
    )
    VALUES (p_task_id, 'SUCCESS', v_task.responsible, v_finished_at, v_task.status, 'COMPLETED')
    RETURNING kitchen_task_event_id INTO v_event_id;

    FOR v_batch IN
        SELECT b.ingredient_batch_id, SUM(b.amount) AS amount
        FROM jsonb_to_recordset(p_batches) AS b(ingredient_batch_id bigint, amount int)
        GROUP BY b.ingredient_batch_id
        ORDER BY b.ingredient_batch_id
    LOOP
        SELECT ib.status, ib.qty_remain INTO v_batch_status, v_available
        FROM ingredient_batches AS ib
        WHERE ib.ingredient_batch_id = v_batch.ingredient_batch_id
          AND ib.restaurant_id = v_task.restaurant_id
        FOR NO KEY UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'batch % is unavailable in restaurant %',
                v_batch.ingredient_batch_id, v_task.restaurant_id;
        END IF;

        IF v_batch_status NOT IN ('IN_STOCK', 'IN_USE') OR v_batch.amount > v_available THEN
            RAISE EXCEPTION 'cannot use batch %: status %, requested %, remaining %',
                v_batch.ingredient_batch_id, v_batch_status, v_batch.amount, v_available;
        END IF;

        INSERT INTO decommissions (
            ingredient_batch_id, kitchen_task_event_id, written_off_at, write_off_type, amount
        )
        VALUES (v_batch.ingredient_batch_id, v_event_id, v_finished_at, 'PRODUCTION', v_batch.amount);
    END LOOP;

    WITH active_standards AS (
        SELECT DISTINCT ON (rs.ingredient_id) rs.ingredient_id, rs.standart_amount AS amount
        FROM recipe_standarts AS rs
        WHERE v_task.operation_no = 1
          AND rs.recipe_id = v_position.recipe_id
          AND rs.start_date <= v_task.assignation_time::date
          AND (rs.end_date IS NULL OR rs.end_date >= v_task.assignation_time::date)
        ORDER BY rs.ingredient_id, rs.start_date DESC, rs.recipe_standart_id DESC
    ),
    recipe_amounts AS (
        SELECT s.ingredient_id, s.amount
        FROM active_standards AS s
        UNION ALL
        SELECT m.ingredient_id, COALESCE(m.amount, 0)
        FROM order_position_modifications AS opm
        JOIN modifiers AS m ON m.modifier_id = opm.modifier_id
        WHERE v_task.operation_no = 1
          AND opm.order_position_id = v_position.order_position_id
          AND m.ingredient_id IS NOT NULL
    ),
    normative AS (
        SELECT ra.ingredient_id,
               GREATEST(SUM(ra.amount)::numeric, 0) * v_position.qty AS amount
        FROM recipe_amounts AS ra
        GROUP BY ra.ingredient_id
    ),
    actual AS (
        SELECT ib.ingredient_id, SUM(d.amount) AS amount
        FROM decommissions AS d
        JOIN ingredient_batches AS ib ON ib.ingredient_batch_id = d.ingredient_batch_id
        WHERE d.kitchen_task_event_id = v_event_id
        GROUP BY ib.ingredient_id
    )
    SELECT COALESCE(
        jsonb_agg(jsonb_build_object(
            'ingredient_id', ingredient_id,
            'normative_amount', COALESCE(n.amount, 0),
            'actual_amount', COALESCE(a.amount, 0),
            'deviation', COALESCE(a.amount, 0) - COALESCE(n.amount, 0)
        ) ORDER BY ingredient_id),
        '[]'::jsonb
    )
    INTO p_deviations
    FROM normative AS n
    FULL JOIN actual AS a USING (ingredient_id);

    UPDATE kitchen_tasks AS kt
    SET status = 'COMPLETED', finish_time = v_finished_at
    WHERE kt.kitchen_task_id = p_task_id;
END;
$$;
