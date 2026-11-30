-- openGauss / GaussDB (PostgreSQL 兼容) 初始化脚本
-- 用法：先创建 database digital_book，再在 digital_book 中执行本脚本
-- 注意：本脚本只建结构，不包含演示数据；数据由 MySQL 导出的 CSV/INSERT 导入。

CREATE SCHEMA IF NOT EXISTS digital_book;
SET search_path TO digital_book;

CREATE TABLE IF NOT EXISTS book (
    book_id     SERIAL PRIMARY KEY,
    book_name   VARCHAR(50) NOT NULL,
    book_author VARCHAR(50) NOT NULL,
    isbn        VARCHAR(20) NOT NULL,
    stock       INT NOT NULL
);

CREATE TABLE IF NOT EXISTS book_detail (
    book_id      INT PRIMARY KEY REFERENCES book(book_id) ON DELETE CASCADE,
    book_name    VARCHAR(50) NOT NULL,
    book_author  VARCHAR(50) NOT NULL,
    publisher    VARCHAR(50) NOT NULL,
    "time"       VARCHAR(10) NOT NULL,
    image        VARCHAR(100),
    introduction TEXT
);

CREATE TABLE IF NOT EXISTS u_user (
    user_id   SERIAL PRIMARY KEY,
    user_name VARCHAR(50) UNIQUE,
    password  VARCHAR(100),
    age       INT,
    sex       VARCHAR(5),
    phone     VARCHAR(30)
);

CREATE TABLE IF NOT EXISTS r_role (
    role_id   SMALLINT PRIMARY KEY,
    role_name VARCHAR(50)
);

CREATE TABLE IF NOT EXISTS privilege (
    privilege_id   SMALLINT PRIMARY KEY,
    privilege_name VARCHAR(50)
);

CREATE TABLE IF NOT EXISTS user_role (
    id      SERIAL PRIMARY KEY,
    user_id INT NOT NULL REFERENCES u_user(user_id) ON DELETE CASCADE,
    role_id SMALLINT NOT NULL REFERENCES r_role(role_id),
    UNIQUE (user_id)
);

CREATE TABLE IF NOT EXISTS role_privilege (
    id           SERIAL PRIMARY KEY,
    role_id      SMALLINT NOT NULL REFERENCES r_role(role_id),
    privilege_id SMALLINT NOT NULL REFERENCES privilege(privilege_id),
    UNIQUE (role_id, privilege_id)
);

CREATE TABLE IF NOT EXISTS borrow_info (
    user_id     INT NOT NULL REFERENCES u_user(user_id),
    user_name   VARCHAR(50) NOT NULL,
    book_id     INT NOT NULL REFERENCES book(book_id),
    book_name   VARCHAR(50) NOT NULL,
    borrow_time BIGINT NOT NULL,
    deadline    BIGINT NOT NULL,
    PRIMARY KEY (book_id, user_id)
);

CREATE TABLE IF NOT EXISTS user_log (
    log_id      BIGSERIAL PRIMARY KEY,
    user_id     INT,
    role_id     SMALLINT,
    action_time TIMESTAMP,
    action_type SMALLINT,
    description VARCHAR(200),
    user_name   VARCHAR(50),
    role_name   VARCHAR(50)
);

-- Spring Session JDBC 表
CREATE TABLE IF NOT EXISTS spring_session (
    primary_id            CHAR(36) NOT NULL PRIMARY KEY,
    session_id            CHAR(36) NOT NULL UNIQUE,
    creation_time         BIGINT NOT NULL,
    last_access_time      BIGINT NOT NULL,
    max_inactive_interval INT NOT NULL,
    expiry_time           BIGINT NOT NULL,
    principal_name        VARCHAR(100)
);

CREATE TABLE IF NOT EXISTS spring_session_attributes (
    session_primary_id CHAR(36) NOT NULL
        REFERENCES spring_session(primary_id) ON DELETE CASCADE,
    attribute_name     VARCHAR(200) NOT NULL,
    attribute_bytes    BYTEA NOT NULL,
    PRIMARY KEY (session_primary_id, attribute_name)
);

-- 借阅前检查库存：带参数存储函数，由 BorrowInfoMapper.selectStock 调用
CREATE OR REPLACE FUNCTION select_stock_func(book_id_in INT)
RETURNS BOOLEAN AS $$
DECLARE
    total_stock INT;
BEGIN
    SELECT stock INTO total_stock
    FROM digital_book.book
    WHERE book_id = book_id_in;
    RETURN COALESCE(total_stock, 0) > 0;
END;
$$ LANGUAGE plpgsql;

-- 删除借阅记录后回加库存
CREATE OR REPLACE FUNCTION add_book_stock_func()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE book SET stock = stock + 1 WHERE book_id = OLD.book_id;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS delete_borrow_info_trigger ON borrow_info;
CREATE TRIGGER delete_borrow_info_trigger
AFTER DELETE ON borrow_info
FOR EACH ROW EXECUTE PROCEDURE add_book_stock_func();
