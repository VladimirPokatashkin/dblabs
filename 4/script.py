import os
import random
from datetime import date, datetime, time, timedelta
from decimal import Decimal

import psycopg2
from dotenv import load_dotenv
from psycopg2 import sql
from psycopg2.extras import execute_values


N = 500
ROUTE_COUNT = 180
MINUTE = timedelta(minutes=1)


def generate_data(today):
    start_date = today - timedelta(days=ROUTE_COUNT)
    hours = [(time(8), time(23), False) * 7 for _ in range(N)]
    restaurants = [(f"Ресторан №{i}", i, f"ул. Тестовая, д. {i}") for i in range(1, N + 1)]
    meals = [(f"Блюдо №{i}", "Бургеры", Decimal(180 + i * 10)) for i in range(1, N + 1)]
    ingredients = [(f"Ингредиент №{i}", "г", "Склад 1") for i in range(1, N + 1)]
    couriers = [(f"Курьер №{i}",) for i in range(1, N + 1)]
    availability = [(i, i) for i in range(1, N + 1)]
    recipes, standards, modifiers, promotions, incompatible = [], [], [], [], []
    for i in range(1, N + 1):
        for size, amount in (("Стандарт", 100), ("Большой", 150)):
            recipes.append((i, size, start_date, f"Шеф {i}", "ACTIVE"))
            standards.append((len(recipes), i, amount, start_date))
        modifiers.append((f"Дополнительная порция №{i}", i, 20, Decimal(15)))
        base_price = meals[i - 1][2]
        promotions.extend([(i, base_price, Decimal(20)), (i, base_price, Decimal(35))])
        incompatible.append((2 * i - 1, 2 * i))

    batches, routes, orders, payments, applications = [], [], [], [], []
    positions, modifications, tasks, events, write_offs = [], [], [], [], []
    for route_index in range(ROUTE_COUNT):
        i = route_index % N + 1
        day = start_date + timedelta(days=route_index)
        first_order_at = datetime.combine(day, time(12))
        assigned_at = first_order_at + 50 * MINUTE
        routes.append((i, restaurants[i - 1][2], f"Ул. Курьерская, д. {i}",
                       assigned_at.date(), assigned_at.time(), "COMPLETED"))

        batch_id = len(batches) + 1
        expiry = day + timedelta(days=random.randint(5, 28))
        remaining = random.randint(30, 160) if i <= 4 else random.randint(800, 1600)
        used = 0

        # Both orders are ready when the courier is assigned.
        for stop in range(2):
            order_at = first_order_at + stop * 3 * MINUTE
            order_id = len(orders) + 1
            recipe_id = 2 * i - random.randrange(2)
            qty = random.randint(1, 2)
            unit_price = meals[i - 1][2] + (40 if recipe_id % 2 == 0 else 0)
            has_modifier = random.choice([False, True])
            if has_modifier:
                unit_price += modifiers[i - 1][3]
            cancelled = stop == 0 and route_index % 9 == 0
            position_id = len(positions) + 1
            positions.append((order_id, recipe_id, qty, unit_price, "CANCELLED" if cancelled else "READY"))
            if has_modifier:
                modifications.append((position_id, i))

            finish_at = order_at
            for operation_no, station in enumerate(("Гриль", "Сборка"), 1):
                queued_at = finish_at
                started_at = queued_at + random.randint(1, 4) * MINUTE
                finish_at = started_at + random.randint(4, 15) * MINUTE
                state = "CANCELLED" if cancelled else "COMPLETED"
                task_id = len(tasks) + 1
                responsible = f"Повар {i}"
                tasks.append((i, position_id, responsible, station, operation_no, queued_at,
                              queued_at + 12 * MINUTE, None if cancelled else finish_at, state))
                events.append((task_id, "SUCCESS", responsible, started_at, "QUEUED", "EXECUTING"))
                start_event_id = len(events)
                events.append((task_id, "SUCCESS", responsible, finish_at, "EXECUTING", state))
                if operation_no == 1:
                    amount = standards[recipe_id - 1][2] * qty * random.randint(90, 130) // 100
                    write_offs.append((batch_id, start_event_id, recipe_id, None,
                                       "Списание по рецептуре", started_at, "PRODUCTION", amount))
                    used += amount
                    if has_modifier:
                        amount = modifiers[i - 1][2] * qty
                        write_offs.append((batch_id, start_event_id, None, i,
                                           "Списание по модификатору", started_at, "PRODUCTION", amount))
                        used += amount
                if cancelled:
                    break

            if cancelled:
                orders.append((i, None, day, order_at.time(), None, None, None, "CANCELLED"))
                continue

            due_at = order_at + 75 * MINUTE
            delivered_at = assigned_at + (random.randint(12, 35) + stop * 24) * MINUTE
            orders.append((i, len(routes), day, order_at.time(), finish_at, due_at, delivered_at, "COMPLETED"))
            discount = Decimal(0)
            if random.choice([False, True]):
                promotion_id = 2 * i - random.randrange(2)
                discount = promotions[promotion_id - 1][2] * qty
                applications.append((order_id, position_id, promotion_id, discount))
            payments.append((order_id, i, unit_price * qty - discount, day, order_at.time(), "SUCCESS"))

        if route_index % 3 == 0:
            loss = random.randint(5, 20)
            write_offs.append((batch_id, None, None, None, "Производственные потери",
                               assigned_at, "LOSS", loss))
            used += loss
        status = "EXPIRED" if expiry < today else "IN_USE"
        batches.append((i, i, day, used + remaining, remaining, expiry, status))

    return [
        ("operating_hours",
         ", ".join(f"{day}_{field}" for day in ("mon", "tue", "wed", "thu", "fri", "sat", "sun")
                   for field in ("open", "close", "is_closed")), hours),
        ("restaurants", "restaurant_name, operating_hours_id, address", restaurants),
        ("meals", "meal_name, category, price", meals),
        ("ingredients", "ingredient_name, measure_unit, storage_condition", ingredients),
        ("couriers", "courier_name", couriers),
        ("meal_availability", "meal_id, restaurant_id", availability),
        ("recipes", "meal_id, portion_size, start_date, responsible, status", recipes),
        ("recipe_standarts", "recipe_id, ingredient_id, standart_amount, start_date", standards),
        ("ingredient_batches", "ingredient_id, restaurant_id, arrival_date, qty_original, qty_remain, "
                               "best_before_date, status", batches),
        ("modifiers", "modifier_name, ingredient_id, amount, price", modifiers),
        ("modifier_compatibility", "first_modifier_id, second_modifier_id", [(1, 2)]),
        ("modifier_meal_compatibility", "modifier_id, meal_id", availability),
        ("courier_routes", "courier_id, source, destination, date, time, status", routes),
        ("promotions", "related_meal_id, start_price, discount", promotions),
        ("promotion_incompatibilities", "first_promotion_id, second_promotion_id", incompatible),
        ("orders", "restaurant_id, courier_route_id, order_date, order_time, ready_at, delivery_due_at, "
                   "delivered_at, status", orders),
        ("payments", "order_id, restaurant_id, payment_sum, date, time, status", payments),
        ("order_positions", "order_id, recipe_id, qty, price, status", positions),
        ("promotion_applying", "order_id, order_position_id, promotion_id, applied_discount", applications),
        ("order_position_modifications", "order_position_id, modifier_id", modifications),
        ("kitchen_tasks", "restaurant_id, order_position_id, responsible, station_name, operation_no, "
                          "assignation_time, due_at, finish_time, status", tasks),
        ("kitchen_task_events", "kitchen_task_id, status, responsible, event_at, previous_state, new_state", events),
        ("decommissions", "ingredient_batch_id, kitchen_task_event_id, recipe_standart_id, modifier_id, "
                          "reason, written_off_at, write_off_type, amount", write_offs),
    ]


def main():
    load_dotenv()
    config = {
        "dbname": os.getenv("DB_NAME"),
        "user": os.getenv("DB_USER"),
        "password": os.getenv("DB_PASSWORD"),
        "host": os.getenv("DB_HOST"),
        "port": os.getenv("DB_PORT"),
    }
    conn = psycopg2.connect(**config)
    try:
        with conn, conn.cursor() as cur:
            cur.execute("SELECT CURRENT_DATE")
            data = generate_data(cur.fetchone()[0])
            # The fixture references identities in insertion order.
            cur.execute("LOCK TABLE " + ", ".join(table for table, _, _ in data) + " IN EXCLUSIVE MODE")
            for table, _, _ in data:
                cur.execute(f"SELECT EXISTS (SELECT 1 FROM {table})")
                if cur.fetchone()[0]:
                    raise SystemExit(f"Таблица {table} уже содержит данные. Нужна пустая схема.")
            for table, columns, rows in data:
                cur.execute(
                    "SELECT attname FROM pg_attribute WHERE attrelid = %s::regclass AND attidentity <> ''",
                    (table,),
                )
                for (identity_column,) in cur.fetchall():
                    cur.execute(sql.SQL("ALTER TABLE {} ALTER COLUMN {} RESTART WITH 1").format(
                        sql.Identifier(table), sql.Identifier(identity_column),
                    ))
                if rows:
                    execute_values(cur, f"INSERT INTO {table} ({columns}) VALUES %s", rows)
        print("Тестовые данные загружены.")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
