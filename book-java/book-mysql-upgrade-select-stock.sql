-- 已有 MySQL digital_book 库升级：补借阅库存检查函数。
-- 用法：
--   mysql -uroot -p digital_book < book-mysql-upgrade-select-stock.sql
--
-- 说明：
--   - 本文件不重建表、不清数据；
--   - 新库直接执行 book-mysql.sql 即可，不需要再执行本文件；
--   - 非 root 应用账号需要 EXECUTE 权限，见文件末尾注释。

USE digital_book;

DROP FUNCTION IF EXISTS `select_stock_func`;

DELIMITER $$
CREATE FUNCTION `select_stock_func`(`book_id_in` INT)
    RETURNS BOOLEAN
    DETERMINISTIC
    READS SQL DATA
BEGIN
    DECLARE total_stock INT;
    SELECT `stock` INTO total_stock FROM `book` WHERE `book_id` = `book_id_in`;
    RETURN COALESCE(total_stock, 0) > 0;
END$$
DELIMITER ;

-- 非 root 应用账号需要函数执行权限。把 book_app@% 换成实际账号后执行：
-- GRANT EXECUTE ON FUNCTION digital_book.select_stock_func TO 'book_app'@'%';
