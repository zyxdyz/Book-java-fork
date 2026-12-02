-- 为缺少 book_detail 的书籍补一条详情。
-- 当前 CSV 导入的三本演示书使用真实出版社/年份/简介，其余缺失书籍使用默认值。
-- 在 digital_book 主库上以 omm 执行。

INSERT INTO digital_book.book_detail
    (book_id, book_name, book_author, publisher, "time", image, introduction)
SELECT
    b.book_id,
    b.book_name,
    b.book_author,
    CASE b.isbn
        WHEN '9787536692930' THEN '重庆出版社'
        WHEN '9787544258609' THEN '南海出版公司'
        WHEN '9787544766500' THEN '译林出版社'
        ELSE '未知'
    END,
    CASE b.isbn
        WHEN '9787536692930' THEN '2008'
        WHEN '9787544258609' THEN '2013'
        WHEN '9787544766500' THEN '2016'
        ELSE '未知'
    END,
    NULL,
    CASE b.isbn
        WHEN '9787536692930' THEN '地球文明向宇宙发出啼声，三体文明由此接触人类。'
        WHEN '9787544258609' THEN '一桩没有破绽的命案，牵出两个孩子长达十九年的共生关系。'
        WHEN '9787544766500' THEN '以孩子视角讲述种族偏见与正义，是美国现代文学经典。'
        ELSE '暂无简介'
    END
FROM digital_book.book b
LEFT JOIN digital_book.book_detail d ON d.book_id = b.book_id
WHERE d.book_id IS NULL;
