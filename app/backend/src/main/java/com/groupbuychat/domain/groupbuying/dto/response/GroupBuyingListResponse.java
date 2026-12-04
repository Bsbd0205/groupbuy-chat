package com.groupbuychat.domain.groupbuying.dto.response;

import lombok.AllArgsConstructor;
import lombok.Builder;
import lombok.Getter;
import lombok.NoArgsConstructor;

import java.util.List;

@Getter
@Builder
@NoArgsConstructor
@AllArgsConstructor
public class GroupBuyingListResponse {

    private List<GroupBuyingPostResponse> posts;
    private Integer totalCount; // 이번 응답의 글 수
    private Integer page;
    private Boolean hasNext;    // 다음 페이지가 있는지 (전체 개수 COUNT 쿼리를 피하려고 Slice 사용)
}