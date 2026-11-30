-- 把 digital_book 的业务对象所有权转给 book_app。
-- 目的：让 book_app 能完整执行 gs_dump，并为后续 gs_restore 留出 DDL 权限。
-- 由 02-init-db.sh 在导入数据后以 omm 执行。

ALTER SCHEMA digital_book OWNER TO book_app;

ALTER TABLE digital_book.book OWNER TO book_app;
ALTER TABLE digital_book.book_detail OWNER TO book_app;
ALTER TABLE digital_book.borrow_info OWNER TO book_app;
ALTER TABLE digital_book.privilege OWNER TO book_app;
ALTER TABLE digital_book.r_role OWNER TO book_app;
ALTER TABLE digital_book.role_privilege OWNER TO book_app;
ALTER TABLE digital_book.spring_session OWNER TO book_app;
ALTER TABLE digital_book.spring_session_attributes OWNER TO book_app;
ALTER TABLE digital_book.u_user OWNER TO book_app;
ALTER TABLE digital_book.user_log OWNER TO book_app;
ALTER TABLE digital_book.user_role OWNER TO book_app;

ALTER SEQUENCE digital_book.book_book_id_seq OWNER TO book_app;
ALTER SEQUENCE digital_book.role_privilege_id_seq OWNER TO book_app;
ALTER SEQUENCE digital_book.u_user_user_id_seq OWNER TO book_app;
ALTER SEQUENCE digital_book.user_log_log_id_seq OWNER TO book_app;
ALTER SEQUENCE digital_book.user_role_id_seq OWNER TO book_app;

ALTER FUNCTION digital_book.add_book_stock_func() OWNER TO book_app;
ALTER FUNCTION digital_book.select_stock_func(INT) OWNER TO book_app;
