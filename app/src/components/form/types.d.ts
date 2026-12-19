type UpdateResponse =
  | {
      status: "success";
      message: string;
    }
  | {
      status: "error";
      message: string;
      /** The full explanation behind the message, shown behind an (i), e.g. an identifier rule's. */
      details?: string | null;
      errors?: Array<{
        path: string;
        message: string;
      }>;
    }
  | null;

 type SchemaType =
   | "general-info"
   | "demographic-info"
   | "sector"
   | "legal-form";
