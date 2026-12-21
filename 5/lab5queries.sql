WITH base AS (
    SELECT
        kt.kitchen_task_id,
        kt.restaurant_id,
        kt.station_name,
        kt.operation_no,
        kt.order_position_id,
        kt.due_at,
        kt.finish_time,
        MIN(kte.event_at) AS start_time
    FROM kitchen_tasks kt
    JOIN kitchen_task_events kte ON kte.kitchen_task_id = kt.kitchen_task_id
    WHERE kte.new_state = 'EXECUTING'
    AND kte.status = 'SUCCESS'
    AND kt.status = 'COMPLETED'
    GROUP BY kt.kitchen_task_id
), task_stats AS (
    SELECT
        (b.finish_time - b.start_time) AS cooking_duration,
        b.finish_time > b.due_at AS overdue,
        b.start_time - LAG(b.finish_time) OVER (
            PARTITION BY b.order_position_id
            ORDER BY b.operation_no
        ) AS waiting_between_operations,
        b.kitchen_task_id,
        b.restaurant_id,
        b.station_name,
        b.finish_time
    FROM base b
), month_stats AS (
    SELECT
        restaurant_id, station_name,
        date_trunc('month', ts.finish_time)::date AS month,
        COUNT(ts.kitchen_task_id) AS tasks_completed,
        AVG(ts.cooking_duration) AS avg_cooking_time,
        AVG(waiting_between_operations) AS avg_waiting_between_operations,
        ROUND(100.0 * COUNT(*) FILTER (WHERE ts.overdue) / COUNT(*), 2)
        AS overdue_pct
    FROM task_stats ts
    GROUP BY restaurant_id, station_name, month
)   SELECT
        ms.restaurant_id,ms.month,ms.tasks_completed,ms.avg_cooking_time,ms.avg_waiting_between_operations,ms.overdue_pct,
        ms.avg_cooking_time - prev.avg_cooking_time AS avg_cooking_time_difference,
        DENSE_RANK() OVER (
            PARTITION BY ms.restaurant_id, ms.month
            ORDER BY ms.avg_cooking_time
        ) AS station_rank
    FROM month_stats ms
    LEFT JOIN month_stats prev
    ON prev.restaurant_id = ms.restaurant_id
    AND prev.station_name = ms.station_name
    AND prev.month = (ms.month - INTERVAL '1 month')::date
    ORDER BY ms.restaurant_id, ms.month, station_rank, ms.station_name;



WITH normative_recipes AS (
    SELECT
        SUM(rs.standart_amount * op.qty) AS normative_qty,
        date_trunc('month', o.order_date)::date AS month,
        i.*,
        rest.*
    FROM order_positions op
    JOIN recipes r ON op.recipe_id = r.recipe_id
    JOIN recipe_standarts rs ON rs.recipe_id = r.recipe_id
        AND rs.end_date IS NULL
    JOIN ingredients i ON rs.ingredient_id = i.ingredient_id
    JOIN orders o ON o.order_id = op.order_id
    JOIN restaurants rest ON o.restaurant_id = rest.restaurant_id
    GROUP BY i.ingredient_id, rest.restaurant_id, month
), normative_modifiers AS (
    SELECT
        SUM(m.amount * op.qty) AS normative_qty,
        date_trunc('month', o.order_date)::date AS month,
        i.*,
        r.*
    FROM order_positions op
    JOIN order_position_modifications opm ON op.order_position_id = opm.order_position_id
    JOIN modifiers m ON opm.modifier_id = m.modifier_id
    JOIN ingredients i ON m.ingredient_id = i.ingredient_id
    JOIN orders o ON o.order_id = op.order_id
    JOIN restaurants r ON r.restaurant_id = o.restaurant_id
    GROUP BY i.ingredient_id, r.restaurant_id, month
), normative AS (
   SELECT
       ingredient_id, restaurant_id, month,
       SUM(q.normative_qty) AS qty
   FROM (
        SELECT restaurant_id, ingredient_id, month, normative_qty
        FROM normative_modifiers nm

        UNION ALL

        SELECT restaurant_id, ingredient_id, month, normative_qty
        FROM normative_recipes nr
   ) AS q
   GROUP BY ingredient_id, restaurant_id, month
), excess AS (
    SELECT
        r.restaurant_id,
        ib.ingredient_id,
        date_trunc('month', d.written_off_at)::date AS month,
        n.qty AS normative_decommission,
        SUM(d.amount) AS real_qty,
        SUM(d.amount) FILTER (WHERE d.write_off_type = 'LOSS') AS loss_qty,
        SUM(d.amount) FILTER (WHERE d.write_off_type = 'PRODUCTION') AS prod_qty,
        (SUM(d.amount) - n.qty) AS abs_value,
        100.0 * (SUM(d.amount) - n.qty) / NULLIF(n.qty, 0) AS percent
    FROM decommissions d
    JOIN ingredient_batches ib ON d.ingredient_batch_id = ib.ingredient_batch_id
    JOIN restaurants r ON ib.restaurant_id = r.restaurant_id
    JOIN normative n
        ON n.ingredient_id = ib.ingredient_id
        AND n.restaurant_id = r.restaurant_id
        AND n.month = date_trunc('month', d.written_off_at)::date
    GROUP BY r.restaurant_id, ib.ingredient_id, date_trunc('month', d.written_off_at)::date, n.qty
    HAVING ROUND(100.0 * (SUM(d.amount) - n.qty) / NULLIF(n.qty, 0), 2) > 10
)   SELECT
        e.restaurant_id,
        e.ingredient_id,
        e.month,
        e.normative_decommission,
        e.real_qty AS real_decommission,
        e.loss_qty AS loss,
        e.prod_qty AS production,
        e.abs_value AS absolute_excess,
        ROUND(e.percent, 2) AS excess_percenatge
    FROM excess e
    ORDER BY e.abs_value DESC;



WITH remainder AS (
    SELECT
        r.restaurant_id,
        i.ingredient_id,
        SUM(ib.qty_remain) AS total_remaining
    FROM ingredient_batches ib
    JOIN restaurants r ON r.restaurant_id = ib.restaurant_id
    JOIN ingredients i ON i.ingredient_id = ib.ingredient_id
    WHERE ib.best_before_date > now()
    AND ib.written_off_date IS NULL
    GROUP BY r.restaurant_id, i.ingredient_id
), overdue_soon_batches AS (
    SELECT
        ib.restaurant_id,
        ib.ingredient_id,
        COUNT(*) FILTER ( WHERE ib.best_before_date < now() + INTERVAL '7 days') AS overdue_soon
    FROM ingredient_batches ib
    GROUP BY ib.restaurant_id, ib.ingredient_id
), avg_daily_spending AS (
    SELECT
        ib.restaurant_id,
        ib.ingredient_id,
        SUM(d.amount) FILTER ( WHERE written_off_at >= now() - INTERVAL '30 days') / 30.0 AS avg_daily_spending
    FROM decommissions d
    JOIN ingredient_batches ib ON d.ingredient_batch_id = ib.ingredient_batch_id
    GROUP BY ib.restaurant_id, ib.ingredient_id
)   SELECT
        r.restaurant_id,
        r.ingredient_id,
        r.total_remaining AS total_remaining,
        osb.overdue_soon AS batches_overdue_soon,
        COALESCE(ads.avg_daily_spending, 0) AS avg_daily_spending,
        r.total_remaining / NULLIF(ads.avg_daily_spending, 0)AS days_to_over
    FROM remainder r
    JOIN overdue_soon_batches osb ON osb.restaurant_id = r.restaurant_id AND osb.ingredient_id = r.ingredient_id
    LEFT JOIN avg_daily_spending ads ON ads.restaurant_id = r.restaurant_id AND ads.ingredient_id = r.ingredient_id;


WITH order_prices AS (
    SELECT
        o.order_id,
        SUM(op.price * op.qty) AS order_price
    FROM order_positions op
    JOIN orders o ON op.order_id = o.order_id
    GROUP BY o.order_id
), promo_sales AS (
    SELECT
        pa.promotion_id,
        pa.order_id,
        pa.order_position_id,
        o.restaurant_id,
        o.order_date,
        op.qty,
        pa.applied_discount,
        op.price * op.qty - pa.applied_discount AS net_revenue
    FROM promotion_applying pa
    JOIN order_positions op ON op.order_id = pa.order_id
        AND op.order_position_id = pa.order_position_id
    JOIN orders o ON o.order_id = pa.order_id
),  promotion_stats AS (
    SELECT
        promotion_id,
        COUNT(DISTINCT order_id) AS orders,
        SUM(qty) AS meals,
        SUM(applied_discount) AS total_discount,
        SUM(net_revenue) AS revenue,
        AVG(applied_discount) AS avg_discount
    FROM promo_sales
    GROUP BY promotion_id
), orders_with_flag AS (
    SELECT
        o.restaurant_id,
        op.order_price,
        EXISTS (
            SELECT 1
            FROM promotion_applying pa
            WHERE pa.order_id = op.order_id
        ) AS has_promotion
    FROM order_prices op
    JOIN orders o ON o.order_id = op.order_id
), order_stats AS (
    SELECT
        restaurant_id,
        AVG(order_price) FILTER (WHERE has_promotion) AS avg_price_with_promotion,
        AVG(order_price) FILTER (WHERE NOT has_promotion) AS avg_price_without_promotion,
        100.0 * COUNT(*) FILTER (WHERE has_promotion) / COUNT(*) AS orders_with_promotion_pct
    FROM orders_with_flag
    GROUP BY restaurant_id
),  promotion_monthly AS (
    SELECT
        promotion_id,
        date_trunc('month', order_date)::date AS month,
        SUM(net_revenue) AS revenue
    FROM promo_sales
    GROUP BY promotion_id, month
),  monthly_change AS (
    SELECT
        cur.promotion_id,
        cur.month,
        cur.revenue,
        cur.revenue - prev.revenue AS revenue_change,
        SUM(cur.revenue) OVER (
            PARTITION BY cur.promotion_id
            ORDER BY cur.month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS running_revenue
    FROM promotion_monthly cur
    LEFT JOIN promotion_monthly prev ON prev.promotion_id = cur.promotion_id
        AND prev.month = (cur.month - INTERVAL '1 month')::date
), promo_restaurant_month AS (
    SELECT DISTINCT
        promotion_id,
        restaurant_id,
        date_trunc('month', order_date)::date AS month
    FROM promo_sales
), ranked_promotions AS (
    SELECT
        ps.*,
        DENSE_RANK() OVER (ORDER BY revenue DESC) AS revenue_rank,
        DENSE_RANK() OVER (ORDER BY avg_discount DESC) AS discount_rank
    FROM promotion_stats ps
)   SELECT
    rp.promotion_id,
    prm.restaurant_id,
    mc.month,
    rp.orders AS orders_all_time,
    rp.meals AS meals_all_time,
    rp.total_discount AS discount_all_time,
    rp.revenue AS revenue_all_time,
    rp.avg_discount,
    rp.revenue_rank,
    rp.discount_rank,
    mc.revenue AS monthly_revenue,
    mc.revenue_change,
    mc.running_revenue,
    os.avg_price_with_promotion,
    os.avg_price_without_promotion,
    os.orders_with_promotion_pct
FROM monthly_change mc
JOIN ranked_promotions rp USING (promotion_id)
JOIN promo_restaurant_month prm USING (promotion_id, month)
LEFT JOIN order_stats os ON os.restaurant_id = prm.restaurant_id
ORDER BY rp.revenue_rank, rp.promotion_id, mc.month, prm.restaurant_id;


WITH route_orders AS (
    SELECT
        cr.courier_id,
        cr.courier_route_id,
        date_trunc('month', cr.date)::date AS month,
        o.status = 'COMPLETED' AND o.delivered_at IS NOT NULL AS is_delivered,
        o.delivered_at - GREATEST(o.ready_at, cr.date + cr.time) AS delivery_time,
        o.delivered_at - o.delivery_due_at AS delay
    FROM courier_routes cr
    JOIN orders o ON o.courier_route_id = cr.courier_route_id
), courier_stats_monthly AS (
    SELECT
        courier_id,
        month,
        COUNT(*) FILTER (WHERE is_delivered) AS orders_completed,
        AVG(delivery_time) FILTER (WHERE is_delivered) AS avg_delivery_time,
        COUNT(*) FILTER (WHERE is_delivered AND delay > INTERVAL '0') AS deliveries_delayed,
        MAX(delay) FILTER (WHERE is_delivered AND delay > INTERVAL '0') AS max_delay,
        100.0 * COUNT(*) FILTER (WHERE is_delivered AND delay > INTERVAL '0')
            / NULLIF(COUNT(delay) FILTER (WHERE is_delivered), 0) AS delayed_percent,
        COUNT(*)::numeric / COUNT(DISTINCT courier_route_id) AS avg_orders_on_route
    FROM route_orders
    GROUP BY courier_id, month
)
SELECT
    cur.courier_id,
    c.courier_name,
    cur.month,
    cur.orders_completed,
    cur.avg_delivery_time,
    cur.deliveries_delayed,
    cur.max_delay,
    ROUND(cur.delayed_percent, 2) AS delayed_percent,
    ROUND(cur.avg_orders_on_route, 2) AS avg_orders_on_route,
    ROUND(cur.delayed_percent - prev.delayed_percent, 2) AS delay_change_pp,
    CASE WHEN cur.delayed_percent IS NOT NULL THEN
        DENSE_RANK() OVER (
            PARTITION BY cur.month
            ORDER BY cur.delayed_percent NULLS LAST
        )
    END AS punctuality_rank
FROM courier_stats_monthly cur
JOIN couriers c ON c.courier_id = cur.courier_id
LEFT JOIN courier_stats_monthly prev ON prev.courier_id = cur.courier_id
   AND prev.month = (cur.month - INTERVAL '1 month')::date
ORDER BY cur.month, punctuality_rank NULLS LAST, cur.courier_id;