-- 在已有 digital_book 库上创建借阅库存检查函数。
-- 用法（PRIMARY 节点，root）：
--   su - omm -c "export GAUSSHOME=/opt/software/openGauss; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gsql -d digital_book -p 5432 -v ON_ERROR_STOP=1 -f /root/06-stock-function.sql"
--
-- 新库由 book-gauss-init.sql 直接创建该函数；本文件用于已部署环境的增量升级。
-- 执行顺序：先执行本文件，再部署调用该函数的 war。

CREATE OR REPLACE FUNCTION digital_book.select_stock_func(book_id_in INT)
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

ALTER FUNCTION digital_book.select_stock_func(INT) OWNER TO book_app;

-- 默认 PUBLIC 已有 EXECUTE；显式授予业务账号，避免环境差异。
GRANT EXECUTE ON FUNCTION digital_book.select_stock_func(INT) TO book_app;
