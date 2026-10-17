CREATE TABLE operating_hours (
	operating_hours_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    mon_open TIME,
    mon_close TIME,
    mon_is_closed BOOLEAN DEFAULT FALSE,
    tue_open TIME,
    tue_close TIME,
    tue_is_closed BOOLEAN DEFAULT FALSE,
    wed_open TIME,
    wed_close TIME,
    wed_is_closed BOOLEAN DEFAULT FALSE,
    thu_open TIME,
    thu_close TIME,
    thu_is_closed BOOLEAN DEFAULT FALSE,
    fri_open TIME,
    fri_close TIME,
    fri_is_closed BOOLEAN DEFAULT FALSE,
    sat_open TIME,
    sat_close TIME,
    sat_is_closed BOOLEAN DEFAULT FALSE,
    sun_open TIME,
    sun_close TIME,
    sun_is_closed BOOLEAN DEFAULT FALSE
);

CREATE TABLE restaurants (
	restaurant_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	restaurant_name VARCHAR(150) NOT NULL,
	operating_hours_id BIGINT NOT NULL REFERENCES operating_hours(operating_hours_id) ON DELETE RESTRICT,
	address TEXT NOT NULL UNIQUE,
	status VARCHAR(50) DEFAULT 'ACTIVE' NOT NULL
	CHECK (status IN ('ACTIVE', 'INACTIVE'))
);

CREATE TABLE meals (
	meal_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	meal_name VARCHAR(200) UNIQUE NOT NULL,
	category VARCHAR(50) NOT NULL,
	price NUMERIC(10, 2) NOT NULL CHECK (price > 0.00)
);

CREATE TABLE meal_availability (
	meal_id BIGINT REFERENCES meals(meal_id) ON DELETE CASCADE,
	restaurant_id BIGINT REFERENCES restaurants(restaurant_id) ON DELETE CASCADE,
	PRIMARY KEY (meal_id, restaurant_id)
);

CREATE TABLE recipes (
	recipe_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	meal_id BIGINT REFERENCES meals(meal_id) ON DELETE CASCADE,
	start_date DATE NOT NULL,
	end_date DATE,
	responsible VARCHAR(100) NOT NULL,
	status VARCHAR(50) NOT NULL CHECK (status IN ('ACTIVE', 'INACTIVE'))
);

CREATE TABLE ingredients (
    ingredient_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ingredient_name VARCHAR(150) NOT NULL UNIQUE,
    measure_unit VARCHAR(50) NOT NULL,
    storage_condition TEXT
);

CREATE TABLE ingredient_batches (
    ingredient_batch_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ingredient_id BIGINT NOT NULL REFERENCES ingredients(ingredient_id) ON DELETE RESTRICT,
    restaurant_id BIGINT NOT NULL REFERENCES restaurants(restaurant_id) ON DELETE CASCADE,
    arrival_date DATE NOT NULL,
    amount INT NOT NULL CHECK (amount >= 0),
    best_before_date DATE NOT NULL,
    status VARCHAR(50) NOT NULL CHECK (status IN ('IN_STOCK', 'IN_USE', 'EXPIRED', 'DEPLETED', 'QUARANTINE'))
);

CREATE TABLE recipe_standarts (
    recipe_standart_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    recipe_id BIGINT NOT NULL REFERENCES recipes(recipe_id) ON DELETE CASCADE,
    ingredient_id BIGINT NOT NULL REFERENCES ingredients(ingredient_id) ON DELETE RESTRICT,
    standart_amount INT NOT NULL CHECK (standart_amount > 0),
    start_date DATE NOT NULL,
    end_date DATE
);

CREATE TABLE modifiers (
    modifier_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    modifier_name VARCHAR(150) NOT NULL,
    ingredient_id BIGINT REFERENCES ingredients(ingredient_id) ON DELETE CASCADE,
    amount INT DEFAULT 0,
    price NUMERIC(10, 2) NOT NULL CHECK (price >= 0.00)
);

CREATE TABLE modifier_compability (
    first_modifier_id BIGINT NOT NULL REFERENCES modifier(modifier_id) ON DELETE CASCADE,
    second_modifier_id BIGINT NOT NULL REFERENCES modifier(modifier_id) ON DELETE CASCADE,
    PRIMARY KEY (first_modifier_id, second_modifier_id)
);

CREATE TABLE modifier_meal_compability (
    modifier_id BIGINT NOT NULL REFERENCES modifier(modifier_id) ON DELETE CASCADE,
    meal_id BIGINT NOT NULL REFERENCES meals(meal_id) ON DELETE CASCADE,
    PRIMARY KEY (modifier_id, meal_id)
);

CREATE TABLE couriers (
    courier_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    courier_name VARCHAR(150) NOT NULL,
    is_free BOOLEAN DEFAULT TRUE NOT NULL
);

CREATE TABLE courier_routes (
    courier_route_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    courier_id BIGINT NOT NULL REFERENCES couriers(courier_id) ON DELETE RESTRICT,
    source TEXT NOT NULL,
    destination TEXT NOT NULL,
    status VARCHAR(50) NOT NULL CHECK (status IN ('ASSIGNED', 'ON_ROUTE_TO_RESTAURANT', 'ON_ROUTE_TO_CLIENT', 'COMPLETED', 'FAILED', 'CANCELLED'))
);

CREATE TABLE orders (
    order_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    restaurant_id BIGINT NOT NULL REFERENCES restaurants(restaurant_id) ON DELETE RESTRICT,
    courier_route_id BIGINT REFERENCES courier_routes(courier_route_id) ON DELETE SET NULL,
	order_date DATE NOT NULL,
    order_time TIME NOT NULL,
    status VARCHAR(50) NOT NULL CHECK (status IN ('CREATED', 'COOKING', 'READY', 'DELIVERING', 'COMPLETED', 'CANCELLED'))
);

CREATE TABLE payments (
    payment_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id BIGINT NOT NULL REFERENCES orders(order_id) ON DELETE CASCADE,
    restaurant_id BIGINT NOT NULL REFERENCES restaurants(restaurant_id) ON DELETE RESTRICT,
    payment_sum NUMERIC(10, 2) NOT NULL CHECK (payment_sum > 0.00),
    status VARCHAR(50) NOT NULL CHECK (status IN ('PENDING', 'SUCCESS', 'FAILED', 'REFUNDED', 'PARTIALLY_REFUNDED'))
);

CREATE TABLE promotions(
	promotion_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	related_meal_id BIGINT REFERENCES meals(meal_id) ON DELETE CASCADE,
	start_price NUMERIC(10, 2) CHECK (start_price > 0.00),
	discount NUMERIC(10, 2) CHECK (discount > 0.00),
	discount_measure NUMERIC(4, 2) CHECK (discount_measure > 0.00)
);

CREATE TABLE promotion_applying (
    order_id BIGINT NOT NULL REFERENCES orders(order_id) ON DELETE CASCADE,
    promotion_id BIGINT NOT NULL REFERENCES promotions(promotion_id) ON DELETE CASCADE,
    PRIMARY KEY (order_id, promotion_id)
);

CREATE TABLE order_positions (
    order_position_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id BIGINT NOT NULL REFERENCES orders(order_id) ON DELETE CASCADE,
    recipe_id BIGINT NOT NULL REFERENCES recipes(recipe_id) ON DELETE RESTRICT,
    price NUMERIC(10, 2) NOT NULL CHECK (price > 0),
	status VARCHAR(50) NOT NULL CHECK (status IN ('QUEUED', 'COOKING', 'READY', 'CANCELLED'))
);

CREATE TABLE order_position_modifications (
    order_position_modification_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_position_id BIGINT NOT NULL REFERENCES order_positions(order_position_id) ON DELETE CASCADE,
    modifier_id BIGINT NOT NULL REFERENCES modifiers(modifier_id) ON DELETE RESTRICT
);

CREATE TABLE kitchen_tasks (
    kitchen_task_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    restaurant_id BIGINT NOT NULL REFERENCES restaurants(restaurant_id) ON DELETE RESTRICT,
    order_position_id BIGINT NOT NULL REFERENCES order_positions(order_position_id) ON DELETE CASCADE,
    responsible VARCHAR(150),
    status VARCHAR(50) NOT NULL CHECK (status IN ('QUEUED', 'EXECUTING', 'COMPLETED', 'CANCELLED'))
);

CREATE TABLE kitchen_task_events (
    kitchen_task_event_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    kitchen_task_id BIGINT NOT NULL REFERENCES kitchen_tasks(kitchen_task_id) ON DELETE CASCADE,
    status VARCHAR(100) NOT NULL CHECK (status IN ('SUCCESS', 'FAILED')),
    responsible VARCHAR(150),
    previous_state VARCHAR(50) CHECK (previous_state IN ('QUEUED', 'EXECUTING')),
    new_state VARCHAR(50) NOT NULL CHECK (new_state IN ('EXECUTING', 'COMPLETED', 'CANCELLED'))
);

CREATE TABLE decomissions (
    decomission_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ingredient_batch_id BIGINT NOT NULL REFERENCES ingredient_batches(ingredient_batch_id) ON DELETE CASCADE,
    kitchen_task_event_id BIGINT REFERENCES kitchen_task_events(kitchen_task_event_id) ON DELETE SET NULL,
    recipe_standart_id BIGINT REFERENCES recipe_standarts(recipe_standart_id) ON DELETE SET NULL,
    modifier_id BIGINT REFERENCES modifiers(modifier_id) ON DELETE SET NULL,
    reason TEXT,
    amount INT NOT NULL CHECK (amount > 0)
);
