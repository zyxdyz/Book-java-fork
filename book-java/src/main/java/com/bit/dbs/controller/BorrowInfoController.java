package com.bit.dbs.controller;

import com.bit.dbs.entity.BorrowInfo;
import com.bit.dbs.entity.Privilege;
import com.bit.dbs.entity.UserStatus;
import com.bit.dbs.exception.BasicException;
import com.bit.dbs.service.BookService;
import com.bit.dbs.service.BorrowInfoService;
import com.bit.dbs.utils.ResultBody;
import com.bit.dbs.utils.UserUtils;
import com.bit.dbs.vo.BookSearchReqData;
import com.bit.dbs.vo.BorrowInfoData;
import com.bit.dbs.vo.BorrowInfoSearchData;
import com.bit.dbs.vo.PageRspData;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.*;

import javax.servlet.http.HttpSession;

/**
 * @author fanhongtao
 * 2022/10/13 21:42
 */
@RestController
@RequestMapping("/borrow")
public class BorrowInfoController {

    @Autowired
    private BorrowInfoService borrowInfoService;

    @Autowired
    private BookService bookService;

    /**
     * 根据条件分页查询
     */
    @PostMapping("/search")
    public ResultBody searchByPage(@RequestParam(value = "pageNum", defaultValue = "1") Integer pageNum,
                                   @RequestParam(value = "pageSize", defaultValue = "10") Integer pageSize,
                                   @RequestBody BorrowInfoSearchData query,
                                   HttpSession session) {
        UserUtils.checkPrivilege(Privilege.PRI_READ, "用户无权限查看数据");
        UserStatus status = requireStatus(session);
        if (!hasPrivilege(status, Privilege.PRI_EDIT)) {
            // 读者只能看自己的借阅记录，不能通过请求参数查看别人的记录。
            query.setUserName(status.getUserName());
        }
        PageRspData<BorrowInfo> pageRspData;
        if ("".equals(query.getBookName()) && "".equals(query.getUserName())) {
            pageRspData = borrowInfoService.listByPage(pageNum, pageSize);
        } else {
            pageRspData = borrowInfoService.searchByPage(pageNum, pageSize, query);
        }
        return ResultBody.success("查询成功", pageRspData);
    }

    //删除一个借阅信息（归还）
    @DeleteMapping
    public ResultBody deleteDetail(@RequestBody BorrowInfoData borrowInfo, HttpSession session) {
        UserUtils.checkPrivilege(Privilege.PRI_READ, "用户无权限归还数据");
        UserStatus status = requireStatus(session);
        Integer bookId = borrowInfo.getBookId();
        // 管理员可以归还任意记录；读者只能归还自己的记录，忽略请求体里的 userId。
        Integer userId = hasPrivilege(status, Privilege.PRI_EDIT)
                ? borrowInfo.getUserId()
                : status.getUserId();
        boolean flag = borrowInfoService.deleteOne(userId, bookId);
        if (!flag) {
            throw new BasicException(400, "归还失败");
        }
        return ResultBody.success("归还成功");
    }

    //借一本书
    @PostMapping
    public ResultBody borrowBook(@RequestBody BorrowInfoData borrowInfo, HttpSession session) {
        UserUtils.checkPrivilege(Privilege.PRI_READ, "用户借阅权限");
        // 借阅人必须是当前登录用户，不能使用请求体里的 userId 替别人借书
        UserStatus status = (UserStatus) session.getAttribute(UserUtils.sessionStatusKey);
        if (status == null) {
            throw new BasicException(401, "登录超时，请重新登录");
        }
        Integer userId = status.getUserId();
        Integer bookId = borrowInfo.getBookId();
        boolean flag = borrowInfoService.borrowBook(bookId, userId);
        if (!flag) {
            throw new BasicException(400, "借阅失败");
        }
        return ResultBody.success("借阅成功");
    }

    private UserStatus requireStatus(HttpSession session) {
        UserStatus status = (UserStatus) session.getAttribute(UserUtils.sessionStatusKey);
        if (status == null) {
            throw new BasicException(401, "登录超时，请重新登录");
        }
        return status;
    }

    private boolean hasPrivilege(UserStatus status, int privilegeId) {
        if (status.getPrivileges() == null) {
            return false;
        }
        for (Privilege privilege : status.getPrivileges()) {
            if (Integer.valueOf(privilegeId).equals(privilege.getPrivilegeId())) {
                return true;
            }
        }
        return false;
    }
}
