package com.bit.dbs.mapper;

import com.bit.dbs.entity.BorrowInfo;
import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import org.apache.ibatis.annotations.Param;
import org.apache.ibatis.annotations.Select;

/**
 * @author fanhongtao
 * 2022/10/13 15:32
 */
public interface BorrowInfoMapper extends BaseMapper<BorrowInfo> {

    /**
     * 调用数据库存储函数检查库存。
     */
    @Select("SELECT digital_book.select_stock_func(#{bookId})")
    Boolean selectStock(@Param("bookId") Integer bookId);
}
