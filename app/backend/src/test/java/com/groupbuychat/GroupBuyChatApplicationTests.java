package com.groupbuychat;

import org.junit.jupiter.api.Test;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;

/** 스프링 컨텍스트가 정상적으로 올라오는지 확인 (Redis 연결은 지연 연결이라 없어도 통과) */
@SpringBootTest
@ActiveProfiles("test")
class GroupBuyChatApplicationTests {
    @Test
    void contextLoads() {
    }
}
