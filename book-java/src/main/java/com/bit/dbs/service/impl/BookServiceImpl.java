package com.bit.dbs.service.impl;

import com.bit.dbs.entity.Book;
import com.bit.dbs.entity.BookDetail;
import com.bit.dbs.entity.BorrowInfo;
import com.bit.dbs.exception.BasicException;
import com.bit.dbs.mapper.BookMapper;
import com.bit.dbs.mapper.BorrowInfoMapper;
import com.bit.dbs.service.BookDetailService;
import com.bit.dbs.service.BookService;
import com.bit.dbs.vo.BookSearchReqData;
import com.bit.dbs.vo.PageRspData;
import cn.hutool.core.util.ObjectUtil;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.metadata.IPage;
import com.baomidou.mybatisplus.core.toolkit.Wrappers;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.baomidou.mybatisplus.extension.service.impl.ServiceImpl;
import org.apache.commons.lang3.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Objects;

/**
 * @author fanhongtao
 * 2022/10/13 15:32
 */
@Service
public class BookServiceImpl extends ServiceImpl<BookMapper, Book> implements BookService {

    @Autowired
    private BorrowInfoMapper borrowInfoMapper;

    @Autowired
    private BookDetailService bookDetailService;

    @Override
    public PageRspData<Book> listByPage(Integer pageNum, Integer pageSize) {
        return pageQuery(pageNum, pageSize);
    }

    @Override
    public PageRspData<Book> searchByPage(Integer pageNum, Integer pageSize, BookSearchReqData query) {
        LambdaQueryWrapper<Book> wrapper = Wrappers.lambdaQuery();
        wrapper.like(StringUtils.isNotBlank(query.getBookName()), Book::getBookName, query.getBookName());
        wrapper.like(StringUtils.isNotBlank(query.getBookAuthor()), Book::getBookAuthor, query.getBookAuthor());
        IPage<Book> page = this.baseMapper.selectPage(new Page<>(pageNum, pageSize), wrapper);
        return PageRspData.of(page.getRecords(), page.getTotal(), page.getPages());
    }

    @Override
    @Transactional
    public boolean add(Book reqData) {
        return addWithDetail(reqData, null);
    }

    /**
     * 新增书籍时同步创建书籍详情。
     * detail 为 null 时使用默认详情；CSV 导入时传入扩展字段。
     */
    private boolean addWithDetail(Book reqData, BookDetail detail) {
        LambdaQueryWrapper<Book> wrapper = Wrappers.lambdaQuery();
        wrapper.eq(Book::getISBN, reqData.getISBN());
        Book book = this.getOne(wrapper);
        if (ObjectUtil.isNotNull(book)) {
            throw new BasicException(400, "书籍信息已存在");
        }
        if (!this.save(reqData)) {
            return false;
        }
        if (detail == null) {
            detail = new BookDetail();
            detail.setPublisher("未知");
            detail.setTime("未知");
            detail.setIntroduction("暂无简介");
        }
        detail.setBookId(reqData.getBookId());
        detail.setBookName(reqData.getBookName());
        detail.setBookAuthor(reqData.getBookAuthor());
        return bookDetailService.add(detail);
    }

    @Override
    @Transactional
    public boolean updateBook(Book reqData) {
        Book book = this.getById(reqData.getBookId());
        if (Objects.isNull(book)) {
            throw new BasicException(400, "书籍不存在");
        }
        return this.updateById(reqData);
    }

    @Override
    @Transactional
    public boolean removeBook(Integer bookId) {
        Book book = this.getById(bookId);
        if (Objects.isNull(book)) {
            throw new BasicException(400, "书籍不存在");
        }
        Number borrowCount = borrowInfoMapper.selectCount(
                Wrappers.<BorrowInfo>lambdaQuery().eq(BorrowInfo::getBookId, bookId));
        if (borrowCount != null && borrowCount.longValue() > 0) {
            throw new BasicException(400, "该书籍仍有借阅记录，请先归还后再删除");
        }
        return this.removeById(bookId);
    }

    @Override
    public boolean subOne(Integer bookId) {
        return this.baseMapper.subOne(bookId);
    }

    @Override
    @Transactional
    public int addAll(MultipartFile file) {
        int num = 0;
        try (BufferedReader reader = new BufferedReader(
                new InputStreamReader(file.getInputStream(), StandardCharsets.UTF_8))) {
            String line;
            while ((line = reader.readLine()) != null) {
                line = line.trim();
                if (line.isEmpty()) {
                    continue;
                }
                String[] temp = line.split(",", -1);
                if (temp.length < 4) {
                    throw new BasicException(400, "CSV 格式错误：每行需要 4 列（书名,作者,ISBN,库存）");
                }
                Book book = new Book();
                book.setBookName(temp[0].trim());
                book.setBookAuthor(temp[1].trim());
                book.setISBN(temp[2].trim());
                try {
                    book.setStock(Integer.parseInt(temp[3].trim()));
                } catch (NumberFormatException e) {
                    throw new BasicException(400, "CSV 库存格式错误：" + line);
                }
                // 兼容两种 CSV：
                // 1) 4 列：书名,作者,ISBN,库存
                // 2) 8 列：书名,作者,ISBN,库存,出版社,发行时间,封面,简介
                String publisher = temp.length > 4 && !temp[4].trim().isEmpty() ? temp[4].trim() : "未知";
                String publishTime = temp.length > 5 && !temp[5].trim().isEmpty() ? temp[5].trim() : "未知";
                String image = temp.length > 6 && !temp[6].trim().isEmpty() ? temp[6].trim() : null;
                String introduction = temp.length > 7 && !temp[7].trim().isEmpty() ? temp[7].trim() : "暂无简介";
                BookDetail detail = new BookDetail();
                detail.setPublisher(publisher);
                detail.setTime(publishTime);
                detail.setImage(image);
                detail.setIntroduction(introduction);
                if (!addWithDetail(book, detail)) {
                    throw new BasicException(400, "上传失败：" + book.getBookName());
                }
                num++;
            }
        } catch (BasicException e) {
            throw e;
        } catch (Exception e) {
            throw new BasicException(400, "CSV 导入失败：" + e.getMessage());
        }
        return num;
    }

    private PageRspData<Book> pageQuery(Integer pageNum, Integer pageSize) {
        IPage<Book> page = new Page<>(pageNum, pageSize);
        // 分页
        page = this.baseMapper.selectPage(page, null);
        // 构造结果
        List<Book> records = page.getRecords();
        return PageRspData.of(records, page.getTotal(), page.getPages());
    }
}
