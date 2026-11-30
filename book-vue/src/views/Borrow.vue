<template>
  <div class="">
    <el-breadcrumb separator-class="el-icon-arrow-right">
      <el-breadcrumb-item :to="{ path: '/home' }">首页</el-breadcrumb-item>
      <el-breadcrumb-item>书籍借阅服务</el-breadcrumb-item>
      <el-breadcrumb-item>借阅记录</el-breadcrumb-item>
    </el-breadcrumb>

    <!--搜索-->
    <el-form :inline="true" :model="query" ref="refSearch" class="page-toolbar page-toolbar--form">
      <el-form-item prop="bookName">
        <el-input v-model.trim="query.bookName" placeholder="书籍名称"></el-input>
      </el-form-item>
      <el-form-item v-if="$root.$data.canEdit" prop="userName">
        <el-input v-model.trim="query.userName" placeholder="用户名称"></el-input>
      </el-form-item>
      <el-button type=success @click="searchByParams">搜索</el-button>
    </el-form>
    <div v-if="borrowInfoList.length > 0" class="table-scroll">
    <table class="page-table page-table--borrow full-width center">
      <tr>
        <th>序号</th>
        <th>书名</th>
        <th>借阅时间</th>
        <th>用户</th>
        <th style="width: 150px">操作</th>
      </tr>
      <tr v-for="(item, index) in borrowInfoList" :key="index + ''">
        <td>{{ index + 1 }}</td>
        <td>{{ item.bookName }}</td>
        <td>{{ item.borrowTime | formatTime }}</td>
        <td>{{ item.userName }}</td>
        <td>
          <el-tooltip class=item effect=dark content="归还书籍" placement=top :enterable="false">
            <el-button type=primary size=mini @click="returnBook(item)">
              归还
            </el-button>
          </el-tooltip>
        </td>
      </tr>
    </table>
    </div>
    <div v-if="borrowInfoList.length === 0" class="empty-state">
      <span class="empty-seal" aria-hidden="true">阅</span>
      <p class="empty-title">暂无借阅记录</p>
      <p class="empty-hint">从「书籍列表」选择一本书，开始一次借阅</p>
    </div>

    <!-- 分页 -->
    <el-pagination v-if="borrowInfoList.length > 0" background @size-change="handleSizeChange"
                   @current-change="handleCurrentChange"
                   :current-page="page.pageNum" :page-sizes="[5, 10, 20, 50, 100]" :page-size="page.pageSize"
                   layout="total, sizes, prev, pager, next, jumper" :total="page.total">
    </el-pagination>
  </div>
</template>

<script>
import moment from "moment";

export default {
  data() {
    return {
      borrowInfoList: [],
      page: {//分页查询条件
        total: 0,
        pageNum: 1,
        pageSize: 10,
        pages: 0
      },
      query: {//条件查询条件
        bookName: "",
        userName: ""
      },
      borrowInfo: {
        userId: "",
        bookId: ""
      }
    };
  },

  methods: {
    async getBorrowInfoList() {
      this.clearSearchParams();
      await this.getBorrowInfoListByPage();
    },

    async getBorrowInfoListByPage() {
      const {data: res} = await this.$http.post(
        "/borrow/search?pageNum=" + this.page.pageNum + "&pageSize=" + this.page.pageSize,
        this.query
      );
      if (res.code !== 200) {
        return this.$message.error(res.msg);
      }
      this.page.total = res.data.total;//数据总条数
      this.page.pages = res.data.pages;//页数
      this.borrowInfoList = res.data.records;
    },

    returnBook(info) {
      this.$confirm("归还" + info.userName + "借阅的" + info.bookName + "?", "提示", {
        confirmButtonText: "确定", cancelButtonText: "取消", type: "success",
      }).then(async () => {
        this.borrowInfo.userId = info.userId;
        this.borrowInfo.bookId = info.bookId;
        const {data: res} = await this.$http.delete("/borrow", {data: this.borrowInfo});
        if (res.code !== 200) return this.$message.error(res.msg);
        await this.getBorrowInfoList();
        this.$message.success("归还成功");
      }).catch(() => {
        this.$message.info("已取消归还");
      });
    },

    /* 改变页面大小 */
    handleSizeChange(val) {
      this.page.pageSize = val;
      this.getBorrowInfoListByPage();
    },

    /* 改变当前页码 */
    handleCurrentChange(val) {
      this.page.pageNum = val;
      this.getBorrowInfoListByPage();
    },

    // 清空搜索条件
    clearSearchParams() {
      this.query = {//条件查询条件
        bookName: "",
        userName: ""
      };
    },

    // 点击搜索
    async searchByParams() {
      this.page.pageNum = 1;
      // 这里要等待此方法结果
      await this.getBorrowInfoListByPage();
      if (this.borrowInfoList.length === 0) {
        this.$message.warning("没有符合条件的记录！");
        this.clearSearchParams();
        return this.getBorrowInfoListByPage();
      }
    },
  },

  filters: {
    formatTime(value) {
      return moment(value).format('YYYY年MM月DD日 HH:mm:ss');
    },
  },

  created() {
    this.getBorrowInfoList();
  }
};
</script>

<style lang='less' scoped>
.page-table .el-button {
  margin: 3px 5px !important;
}
</style>
